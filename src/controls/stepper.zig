//! `Stepper` — a horizontal Wizard step indicator: `① ─ ② ─ ③` (ascii7: `(1)-(2)-(3)`).
//!
//! **Step states**: steps before `current` = done (accent color, no brackets); the current step =
//! bracketed and accent (`[2]` in ascii7/cp437, `[②]` in unicode); steps after current = pending (fg,
//! dimmer). Done and pending steps render as a circled digit in unicode (①–⑨, then `(N)` fallback for
//! N > 9 or ascii7 tier). The native rail marks done steps as filled accent boxes and the current step
//! as an accent ring over the panel colour, so it never reads as completed.
//!
//! **Value model**: holds a zero-based index into `[0, step_count)` (a `ClampedIndex`, shared with Pagination). Two modes — either a direct
//! `setCurrent` or a bound `*Signal(usize)`. Both clamp to `[0, step_count - 1]`.
//!
//! **Keys**: Left moves back one step; Right advances one step (clamped, no wrap).
//! Tab/Escape NOT consumed.
//!
//! **Semantic face**: `role = .group`, focusable. No child Controls — steps are inline text.
//!
//! **Widget**: `null` — cell-composite only, no native widget mapping in this wave.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const ClampedIndex = @import("clamped_index.zig").ClampedIndex;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
const glyphs = core.glyphs;
const text_unicode = @import("../text/unicode.zig");

// Unicode circled digits ①–⑨ (U+2460–U+2468), encoded as UTF-8.
// For steps 1–9 in unicode tier; ascii7/cp437 fall back to "(N)".
const circled_digits = [_][]const u8{
    "\xe2\x91\xa0", // ① U+2460
    "\xe2\x91\xa1", // ② U+2461
    "\xe2\x91\xa2", // ③ U+2462
    "\xe2\x91\xa3", // ④ U+2463
    "\xe2\x91\xa4", // ⑤ U+2464
    "\xe2\x91\xa5", // ⑥ U+2465
    "\xe2\x91\xa6", // ⑦ U+2466
    "\xe2\x91\xa7", // ⑧ U+2467
    "\xe2\x91\xa8", // ⑨ U+2468
};

/// Connector between steps: ` ─ ` (unicode) or `-` (ascii7/cp437). Single cell wide per side.
fn connector() []const u8 {
    return switch (glyphs.current()) {
        .ascii7, .cp437 => "-",
        .unicode => "\xe2\x94\x80", // U+2500 ─
    };
}

/// Step indicator glyph: ①–⑨ for unicode; "(N)" for ascii7/cp437 or N > 9.
fn stepGlyph(n: usize, buf: []u8) []const u8 {
    const one_based = n + 1; // display as 1-based
    if (glyphs.current() == .unicode and one_based >= 1 and one_based <= 9) {
        return circled_digits[one_based - 1];
    }
    // ascii7 / cp437 / large step: "(N)"
    return std.mem.print(buf, "({d})", .{one_based}) catch "(??)";
}

fn satU32(n: usize) u32 {
    return @intCast(@min(n, std.math.maxInt(u32)));
}

/// What step `n` draws as when `cur` is the current step: the current one is bracketed (`[2]` / `[②]`),
/// every other step is its glyph. The one source for the render and the measure, so they cannot disagree.
fn stepText(n: usize, cur: usize, buf: []u8) []const u8 {
    if (n != cur) return stepGlyph(n, buf);
    var g: [16]u8 = undefined;
    const inner: []const u8 = if (glyphs.current() == .unicode and n + 1 <= 9)
        circled_digits[n]
    else
        std.mem.print(&g, "{d}", .{n + 1}) catch "?";
    return std.mem.print(buf, "[{s}]", .{inner}) catch "[?]";
}

pub const Stepper = struct {
    control: Control,
    /// The step index (0-based, clamped to `[0, idx.count - 1]`) and the step count (always >= 1; written
    /// only by `init` and `setStepCount`), local or read through a bound signal (`bindStep`).
    idx: ClampedIndex,
    /// Optional callback on step change.
    on_change: ?*const fn (*Control, step: usize, ctx: ?*anyopaque) void = null,

    /// Public `set_value` action: advance one step (coarse agent-facing verb for wizard-step navigation).
    const actions = [_]core.Action{.{ .verb = .set_value, .handler = nextStepHandler }};

    fn nextStepHandler(c: *Control, _: ?*anyopaque) void {
        const self: *Stepper = @fieldParentPtr("control", c);
        self.idx.next(&self.control, .visual, self.on_change);
    }

    pub const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        .paint = paintFn,
        // widget = null — cell-composite only
        .native = .owner_draw,
        .semanticValue = semanticValueFn,
    };

    pub fn init(step_count: usize, current: usize) Stepper {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .group,
                .actions = &actions,
                .on_keystroke = onKeystroke,
            },
            .idx = ClampedIndex.init(step_count, current),
        };
    }

    /// `c` as the `Stepper` embedding it, only if it really is one (vtable identity, not a descriptor kind).
    pub fn fromControl(c: *Control) ?*Stepper {
        return core.downcast(Stepper, c);
    }

    pub fn currentStep(self: *const Stepper) usize {
        return self.idx.get();
    }

    pub fn setCurrent(self: *Stepper, s: usize) void {
        self.idx.setNotify(&self.control, .visual, self.on_change, s);
    }

    /// Change the number of steps (0 counts as 1), clamping the current step into the new range and
    /// invalidating the layout. A clamped current step fires `on_change` like any other step change.
    pub fn setStepCount(self: *Stepper, n: usize) void {
        self.idx.setCount(&self.control, self.on_change, n);
    }

    /// Bind to a `Signal(usize)`. Reads through the signal; `sig.set(s)` drives the stepper.
    pub fn bindStep(self: *Stepper, sig: *Signal(usize)) error{TooManySubscribers}!void {
        try self.idx.bind(&self.control, sig, .visual);
    }

    pub fn unbindStep(self: *Stepper) void {
        self.idx.unbind(&self.control);
    }

    // ── step glyph width in cells ───────────────────────────────────────────────────────────────

    fn stepWidth(n: usize, cur: usize, ctx: core.LayoutContext) u16 {
        // unicode circled digit = 1 cell wide; ascii7 "(N)" = 3 chars for single-digit, etc.; the current
        // step adds its brackets (and loses the parentheses in ascii7).
        var buf: [32]u8 = undefined;
        return ctx.textWidth(stepText(n, cur, &buf));
    }

    fn connectorWidth(ctx: core.LayoutContext) u16 {
        return ctx.textWidth(connector());
    }

    fn stripWidth(self: *const Stepper, ctx: core.LayoutContext) u16 {
        const n = self.idx.count;
        if (n == 0) return 0;
        var w: u16 = 0;
        const conn_w = connectorWidth(ctx);
        const cur = self.currentStep();
        for (0..n) |i| {
            w +|= stepWidth(i, cur, ctx);
            if (i + 1 < n) {
                // " connector " — space on each side
                w +|= 1 +| conn_w +| 1;
            }
            // Every step is at least a cell wide, so the sum saturates within u16 steps: stop there instead of
            // walking a C ABI step count of billions (the strip is clamped to the offered width anyway).
            if (w == std.math.maxInt(u16)) break;
        }
        return w;
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Stepper = @fieldParentPtr("control", c);
        if (avail.h == 0 or avail.w == 0) return .{ .w = 0, .h = 0 };
        const w = @min(self.stripWidth(ctx), avail.w);
        return .{ .w = w, .h = @min(ctx.line_height, avail.h) };
    }

    /// Cells step `i` takes with the connector before it (` ─ `), when `cur` is the current step.
    fn cellSlot(i: usize, cur: usize) u32 {
        var buf: [32]u8 = undefined;
        return @as(u32, text_unicode.displayWidth(stepText(i, cur, &buf))) + 2 + text_unicode.displayWidth(connector());
    }

    /// The first step the cell render draws in a rect `width` cells wide: 0 when the whole strip fits, else a
    /// window that holds the current step with about half the rect after it (less at the end of the strip, where the
    /// rest goes before it). Bounded by `width`, whatever the step count.
    fn cellFirst(self: *const Stepper, cur: usize, width: u16) usize {
        const n = self.idx.count;
        var buf: [32]u8 = undefined;
        const cur_w: u32 = text_unicode.displayWidth(stepText(cur, cur, &buf));
        const room: u32 = @as(u32, width) -| cur_w;
        var after: u32 = 0;
        var j = cur + 1;
        while (j < n) : (j += 1) {
            const w = cellSlot(j, cur);
            if (after + w > room / 2) break;
            after += w;
        }
        // If the strip ends inside the window, the leftover goes before the current step.
        const left = room -| (if (j >= n) after else room / 2);
        var first = cur;
        var used: u32 = 0;
        while (first > 0) {
            const w = cellSlot(first - 1, cur);
            if (used + w > left) break;
            used += w;
            first -= 1;
        }
        return first;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Stepper = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0 or self.idx.count == 0) return;

        const base_fg: Color = s.theme.ink(.{});
        const accent = s.theme.color(.accent);
        const end = r.x +| r.w;
        const cur = self.currentStep();
        const conn = connector();

        var x = r.x;
        var glyph_buf: [32]u8 = undefined;
        // When the strip is wider than the rect the window follows the current step (as the native rail's does),
        // so the current step is never off the right edge.
        for (self.cellFirst(cur, r.w)..self.idx.count) |i| {
            if (x >= end) break;
            // Determine color: done or current = accent; pending = fg
            const col: Color = if (i <= cur) accent else base_fg;
            const glyph = stepText(i, cur, &glyph_buf);
            const gx = x;
            x = render.drawText(s, x, r.y, end, glyph, col);
            if (i == cur) render.focusCue(s, c, gx, x, r.y); // the focused element is the current step
            if (i + 1 < self.idx.count) {
                // Connector: color is accent if both endpoints are done-or-current (i <= cur),
                // meaning the connector between step i and i+1 is "complete" when cur > i.
                const conn_col: Color = if (i < cur) accent else base_fg;
                x = render.drawText(s, x, r.y, end, " ", base_fg);
                x = render.drawText(s, x, r.y, end, conn, conn_col);
                x = render.drawText(s, x, r.y, end, " ", base_fg);
            }
        }
    }

    /// Pixel-paint vtable body (Projection 2) — the native wizard rail: a flat panel band carrying a marker
    /// box per step (done/current = accent fill, pending = bg + a border outline) joined by connector bars
    /// (accent when the segment is complete, i.e. before the current step). No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Stepper = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;
        if (self.idx.count == 0) return;

        const bg_rgba = painter.fill(theme, .bg);
        painter.fillRect(r, bg_rgba);

        const accent_rgba = painter.fill(theme, .accent);
        // Pending markers and incomplete connectors ink `style.fg` (else the border token); done and current keep the
        // accent cue above the style, as a selected row does.
        const border_rgba = if (c.style.fg) |f| painter.resolveColor(f, false) else painter.ink(theme, .border);
        const cur = self.currentStep();

        const total: u32 = @intCast(@min(self.idx.count, std.math.maxInt(u32)));
        const marker: u32 = @min(@as(u32, painter.ps.metrics.line_height), r.h -| 2);
        const cy = r.y +| r.h / 2;
        const my = cy -| marker / 2;
        // Evenly distribute marker centers across the inner width.
        const pad = @as(u32, m.fieldInset());
        const span = r.w -| 2 *| pad -| marker; // the last marker ends at the inner edge, not past it
        // Only the steps that fit are drawn: at most one marker per `marker + 1` px of the span (so a huge step
        // count neither hangs the frame nor stacks its markers on one spot). When some do not fit, the window
        // follows the current step (like Pagination's) and `first` is the index of its first step.
        const fit: u32 = @max(2, span / (marker + 1) +| 1);
        const n: u32 = @min(total, fit);
        const first: u32 = if (total > n) @min(satU32(cur) -| n / 2, total - n) else 0;
        const step_pitch: u32 = if (n > 1) span / (n - 1) else 0;

        // Connectors first (so markers sit on top).
        if (n > 1) {
            var k: u32 = 0;
            while (k + 1 < n) : (k += 1) {
                const i = first + k; // the step index this slot shows
                const cx0 = r.x +| pad +| k *| step_pitch +| marker / 2;
                const cx1 = r.x +| pad +| (k + 1) *| step_pitch;
                const conn_complete = i < cur;
                const conn_rgba = if (conn_complete) accent_rgba else border_rgba;
                if (cx1 > cx0) painter.fillRect(.{ .x = cx0, .y = cy -| 1, .w = cx1 -| cx0, .h = 2 }, conn_rgba);
            }
        }
        // Markers.
        var k: u32 = 0;
        while (k < n) : (k += 1) {
            const i = first + k;
            const mx = r.x +| pad +| k *| step_pitch;
            const box = PixelRect{ .x = mx, .y = my, .w = marker, .h = marker };
            if (i < cur) {
                painter.fillRect(box, accent_rgba);
            } else if (i == cur) {
                // The current step is a ring, not a filled (completed) box.
                painter.fillRect(box, bg_rgba);
                painter.bevelFrame(box, accent_rgba, accent_rgba, @max(1, marker / 4));
                painter.focusCueInk(c, theme, box, m, .bg); // the focused element is the current step (accent bevel: bg-ink ring)
            } else {
                painter.fillRect(box, bg_rgba);
                painter.bevelFrame(box, border_rgba, border_rgba, 1);
            }
        }
    }

    /// The semantic model's typed-value property (01M28M28Q). Reads `currentStep()` LIVE — through the
    /// bound signal when one is bound — so `setCurrent`/`sig.set` is visible to the very next projection
    /// walk with no render pass in between. `label` stays empty: the model carries no per-step labels
    /// today (the ruling's "and its label if the model has one" — it doesn't).
    fn semanticValueFn(c: *const Control) core.SemanticValue {
        const self: *const Stepper = @fieldParentPtr("control", c);
        return .{ .index = .{ .index = satU32(self.currentStep()), .count = satU32(self.idx.count) } };
    }

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *Stepper = @fieldParentPtr("control", c);
        switch (ks) {
            .text => return false,
            .chord => |ch| switch (ch.key) {
                .arrow_left => { // Left — previous step
                    self.idx.prev(&self.control, .visual, self.on_change);
                    return true;
                },
                .arrow_right => { // Right — next step
                    self.idx.next(&self.control, .visual, self.on_change);
                    return true;
                },
                else => return false,
            },
        }
    }
};

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Stepper: init clamps current to step_count-1" {
    var st = Stepper.init(3, 99);
    try testing.expectEqual(@as(usize, 2), st.currentStep());
}

test "Stepper: step_count=0 normalised to 1" {
    const st = Stepper.init(0, 0);
    try testing.expectEqual(@as(usize, 1), st.idx.count);
}

test "Stepper: setCurrent clamps, fires callback on change only" {
    var fired: u32 = 0;
    const cb = struct {
        fn f(_: *Control, _: usize, ctx: ?*anyopaque) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* += 1;
        }
    }.f;
    var st = Stepper.init(4, 0);
    st.on_change = cb;
    st.control.ctx = &fired;

    st.setCurrent(2);
    try testing.expectEqual(@as(usize, 2), st.currentStep());
    try testing.expectEqual(@as(u32, 1), fired);

    st.setCurrent(2); // same value — no callback
    try testing.expectEqual(@as(u32, 1), fired);

    st.setCurrent(99); // clamps to 3
    try testing.expectEqual(@as(usize, 3), st.currentStep());
}

test "Stepper: Left/Right key; clamped at boundaries" {
    var st = Stepper.init(3, 1);

    try testing.expect(st.control.keystroke(Keystroke.key(.arrow_left))); // Left → 0
    try testing.expectEqual(@as(usize, 0), st.currentStep());
    try testing.expect(st.control.keystroke(Keystroke.key(.arrow_left))); // Left at 0 — stays, consumed
    try testing.expectEqual(@as(usize, 0), st.currentStep());

    try testing.expect(st.control.keystroke(Keystroke.key(.arrow_right))); // Right → 1
    try testing.expectEqual(@as(usize, 1), st.currentStep());
    try testing.expect(st.control.keystroke(Keystroke.key(.arrow_right))); // Right → 2
    try testing.expectEqual(@as(usize, 2), st.currentStep());
    try testing.expect(st.control.keystroke(Keystroke.key(.arrow_right))); // Right at last — stays
    try testing.expectEqual(@as(usize, 2), st.currentStep());
}

test "Stepper: Tab/Escape not consumed" {
    var st = Stepper.init(3, 0);
    try testing.expect(!st.control.keystroke(Keystroke.key(.tab)));
    try testing.expect(!st.control.keystroke(Keystroke.key(.escape)));
}

test "Stepper: signal binding — sig.set drives step, invalidates control" {
    var sig = Signal(usize).init(0);
    var st = Stepper.init(4, 0);
    try st.bindStep(&sig);
    st.control.needs_render = false;
    sig.set(2);
    try testing.expect(st.control.needs_render);
    try testing.expectEqual(@as(usize, 2), st.currentStep());
}

test "Stepper: semanticValue publishes the current step, and setCurrent/signal-set is visible with NO render pass in between" {
    var st = Stepper.init(4, 0);
    st.setCurrent(1);
    // Direct vtable call — no measure/arrange/render anywhere in this test.
    try testing.expectEqualDeep(
        core.SemanticValue{ .index = .{ .index = 1, .count = 4, .label = "" } },
        st.control.vtable.semanticValue.?(&st.control),
    );
    st.setCurrent(3);
    try testing.expectEqualDeep(
        core.SemanticValue{ .index = .{ .index = 3, .count = 4, .label = "" } },
        st.control.vtable.semanticValue.?(&st.control),
    );

    // The same holds through a bound signal.
    var sig = Signal(usize).init(0);
    var bound = Stepper.init(4, 0);
    try bound.bindStep(&sig);
    sig.set(2);
    try testing.expectEqualDeep(
        core.SemanticValue{ .index = .{ .index = 2, .count = 4, .label = "" } },
        bound.control.vtable.semanticValue.?(&bound.control),
    );
}

test "Stepper: unbind stops signal invalidation" {
    var sig = Signal(usize).init(0);
    var st = Stepper.init(4, 0);
    try st.bindStep(&sig);
    st.unbindStep();
    st.control.needs_render = false;
    sig.set(3);
    try testing.expect(!st.control.needs_render);
}

test "Stepper: setCurrent writes signal when bound" {
    var sig = Signal(usize).init(0);
    var st = Stepper.init(4, 0);
    try st.bindStep(&sig);
    st.setCurrent(3);
    try testing.expectEqual(@as(usize, 3), sig.get());
}

test "Stepper: measure returns non-zero for 3-step indicator (ascii7)" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    // ascii7: "(1)-(2)-(3)" = 3 + 1+1+1 + 3 + 1+1+1 + 3 = 15
    var st = Stepper.init(3, 0);
    const d = st.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), d.h);
    try testing.expectEqual(@as(u16, 15), d.w);
}

test "Stepper: measure clamps to avail.w" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    var st = Stepper.init(5, 0);
    const d = st.control.measure(.{ .w = 5, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 5), d.w);
}

test "Stepper: avail.h == 0 returns zero" {
    var st = Stepper.init(3, 0);
    const d = st.control.measure(.{ .w = 40, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.h);
}

test "Stepper: children always empty" {
    var st = Stepper.init(3, 1);
    try testing.expectEqual(@as(usize, 0), st.control.vtable.children(&st.control).len);
}

test "Stepper: role = .group, focusable, no native widget" {
    const st = Stepper.init(3, 0);
    try testing.expectEqual(core.Role.group, st.control.role);
    try testing.expect(st.control.on_keystroke != null);
    try testing.expect(st.control.nativeWidget() == null);
}

test "Stepper: render — done steps in accent, pending in fg, connector follows (ascii7)" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    // 3 steps, current=1 (step 2 highlighted): "(1)-(2)-(3)"
    // Positions: (1)=0-2, ' '=3, -=4, ' '=5, (2)=6-8, ' '=9, -=10, ' '=11, (3)=12-14
    var st = Stepper.init(3, 1);
    _ = st.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    st.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 5 });
    var s = try Surface.init(testing.allocator, 40, 5);
    defer s.deinit(testing.allocator);
    st.control.render(&s);

    // Step 1 "(1)" at 0-2: done → accent
    try testing.expectEqualStrings("(", s.at(0, 0).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg);
    // Connector at 4: done side → accent
    try testing.expectEqualStrings("-", s.at(4, 0).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(4, 0).fg);
    // Step 2 "[2]" at 6-8: current → accent, bracketed (not the done steps' "(N)")
    try testing.expectEqualStrings("[", s.at(6, 0).glyph());
    try testing.expectEqualStrings("2", s.at(7, 0).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(6, 0).fg);
    // Connector at 10: between current (1) and pending (2) → fg
    try testing.expectEqualStrings("-", s.at(10, 0).glyph());
    try testing.expectEqual(core.Color.green, s.at(10, 0).fg);
    // Step 3 "(3)" at 12-14: pending → fg
    try testing.expectEqualStrings("(", s.at(12, 0).glyph());
    try testing.expectEqual(core.Color.green, s.at(12, 0).fg);
}

test "Stepper: single step renders without connector" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    var st = Stepper.init(1, 0);
    _ = st.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    st.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 5 });
    var s = try Surface.init(testing.allocator, 40, 5);
    defer s.deinit(testing.allocator);
    st.control.render(&s);
    // Just the current step, "[1]", at accent
    try testing.expectEqualStrings("[", s.at(0, 0).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg);
}

// ── native pixel paint — the step-marker rail + connectors (rendering Projection 2) ─────────────────
const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;

test "Stepper native paint: accent step markers + a complete connector before the current step (defining)" {
    var st = Stepper.init(3, 1); // current = step 1 (0-based); steps 0,1 done/current
    st.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 24 };
    var ps = try PixelSurface.init(testing.allocator, 200, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 24 });
    st.control.paint(&painter, st.control.rect, &pxt.nativeWithBorder(.blue));
    // The done/current step markers fill accent (yellow as bg) somewhere on the rail.
    const accent = pxt.rgbaOf(.yellow, true);
    var found = false;
    var y: u32 = 0;
    while (y < 24 and !found) : (y += 1) {
        var x: u32 = 0;
        while (x < 200) : (x += 1) {
            if (ps.get(x, y) == accent) {
                found = true;
                break;
            }
        }
    }
    try testing.expect(found);
}

test "Stepper native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var st = Stepper.init(3, 1);
    st.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 24 };
    try testing.expect(!st.control.paintEngages(&pxt.cell_only_theme));
    var ps = try PixelSurface.init(testing.allocator, 200, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 24 });
    st.control.paint(&painter, st.control.rect, &pxt.cell_only_theme); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Stepper native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    var st = Stepper.init(3, 1);
    _ = st.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    st.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 5 });
    var s = try Surface.init(testing.allocator, 40, 5);
    defer s.deinit(testing.allocator);
    st.control.render(&s);
    try testing.expectEqualStrings("(", s.at(0, 0).glyph()); // "(1)" unchanged
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg); // done → accent
}

test "Stepper: semantic face — set_value action advances one step" {
    var st = Stepper.init(4, 1);
    try testing.expectEqual(@as(usize, 1), st.control.actions.len);
    try testing.expectEqual(core.Verb.set_value, st.control.actions[0].verb);
    st.control.actions[0].handler.?(&st.control, null);
    try testing.expectEqual(@as(usize, 2), st.currentStep());
    // at last step: no-op (no wrap)
    st.setCurrent(3);
    st.control.actions[0].handler.?(&st.control, null);
    try testing.expectEqual(@as(usize, 3), st.currentStep());
}

test "Stepper: the current step is bracketed, so it reads differently from a done one (cell render)" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    var st = Stepper.init(3, 1);
    _ = st.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    st.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 1 });
    var s = try Surface.init(testing.allocator, 40, 1);
    defer s.deinit(testing.allocator);
    st.control.render(&s);
    var out: [64]u8 = undefined;
    var n: usize = 0;
    for (0..17) |x| {
        const g = s.at(@intCast(x), 0).glyph();
        @memcpy(out[n..][0..g.len], g);
        n += g.len;
    }
    try testing.expectEqualStrings("(1) - [2] - (3)", std.mem.trimEnd(u8, out[0..n], " "));
    // A two-digit current step still measures what it draws.
    var big = Stepper.init(12, 10);
    const d = big.control.measure(.{ .w = 200, .h = 1 }, core.layout.cell);
    big.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = 1 });
    var s2 = try Surface.init(testing.allocator, d.w, 1);
    defer s2.deinit(testing.allocator);
    big.control.render(&s2);
    try testing.expectEqualStrings("]", s2.at(d.w - 8, 0).glyph()); // "[11] - (12)": the bracket closes before the last step
}

test "Stepper native paint: the current step is a ring (centre not filled), done filled, last marker not clipped" {
    var st = Stepper.init(3, 1);
    st.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 24 };
    var ps = try PixelSurface.init(testing.allocator, 200, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 24 });
    st.control.paint(&painter, st.control.rect, &pxt.nativeWithBorder(.blue));
    const accent = pxt.rgbaOf(.yellow, true);
    const bg = pxt.rgbaOf(.black, true);
    const marker: u32 = 8; // the 8x8 test font's line height
    const pm = core.PixelMetrics{};
    const inset: u32 = @as(u32, pm.bevel_width) + pm.control_pad;
    const pitch = (200 - 2 * inset - marker) / 2;
    const cy: u32 = 12;
    // Done marker 0: filled at its centre.
    try testing.expectEqual(accent, ps.get(inset + marker / 2, cy));
    // Current marker 1: accent ring at its edge, panel colour at its centre.
    try testing.expectEqual(accent, ps.get(inset + pitch, cy));
    try testing.expectEqual(bg, ps.get(inset + pitch + marker / 2, cy));
    // Pending marker 2 sits whole inside the rect: its right edge is the inner edge, not clipped.
    const last_x = inset + 2 * pitch;
    try testing.expect(last_x + marker <= 200 - inset);
    try testing.expectEqual(@as(u32, 200 - inset), last_x + marker);
    // ... and it is really painted there: its outline (border token) reaches its last column.
    try testing.expectEqual(pxt.rgbaOf(.blue, false), ps.get(last_x + marker - 1, cy));
}

test "Stepper: setStepCount normalises to >= 1, clamps current and fires on_change once" {
    var fired: u32 = 0;
    var st = Stepper.init(10, 8);
    st.on_change = struct {
        fn f(_: *Control, _: usize, ctx: ?*anyopaque) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* += 1;
        }
    }.f;
    st.control.ctx = &fired;
    st.control.needs_measure = false;
    st.setStepCount(5);
    try testing.expectEqual(@as(usize, 4), st.currentStep());
    try testing.expectEqual(@as(u32, 1), fired);
    try testing.expect(st.control.needs_measure);
    st.setStepCount(0);
    try testing.expectEqual(@as(usize, 1), st.idx.count);
    try testing.expectEqual(@as(usize, 0), st.currentStep());
}

test "Stepper: a step count past u32 saturates in the semantic value (no @intCast panic)" {
    var st = Stepper.init(std.math.maxInt(usize), 5);
    const v = st.control.vtable.semanticValue.?(&st.control);
    try testing.expectEqual(@as(u32, std.math.maxInt(u32)), v.index.count);
    try testing.expectEqual(@as(u32, 5), v.index.index);
}

test "Stepper: a billion steps measure, render and paint in bounded time and keep the current step visible (01M970B92)" {
    var st = Stepper.init(1_000_000_000, 500_000_000);
    const d = st.control.measure(.{ .w = 40, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 40), d.w); // the strip is wider than the offer: clamped to it
    st.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 1 });
    var s = try Surface.init(testing.allocator, 40, 1);
    defer s.deinit(testing.allocator);
    st.control.render(&s); // the cell loop stops at the right edge

    st.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 24 };
    var ps = try PixelSurface.init(testing.allocator, 200, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 24 });
    st.control.paint(&painter, st.control.rect, &pxt.nativeWithBorder(.blue));
    // The current step is a ring (accent border, bg centre) somewhere in the middle of the window.
    const accent = pxt.rgbaOf(.yellow, true);
    var found = false;
    var x: u32 = 0;
    while (x < 200) : (x += 1) {
        if (ps.get(x, 12) == accent) found = true;
    }
    try testing.expect(found);
}

fn rowHas(s: *const Surface, y: u16, needle: []const u8) bool {
    var buf: [128]u8 = undefined;
    var n: usize = 0;
    var x: u16 = 0;
    while (x < s.w and n + 8 <= buf.len) : (x += 1) {
        const g = s.at(x, y).glyph();
        @memcpy(buf[n..][0..g.len], g);
        n += g.len;
    }
    return std.mem.indexOf(u8, buf[0..n], needle) != null;
}

test "Stepper: the cell render windows to the current step when the strip is wider than the rect (01M98VCD2)" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();
    const Case = struct { cur: usize, show: []const u8, hide: []const u8 };
    for ([_]Case{
        .{ .cur = 500, .show = "[501]", .hide = "(1) - (2)" },
        .{ .cur = 999, .show = "[1000]", .hide = "(1) - (2)" },
        .{ .cur = 0, .show = "[1] - (2)", .hide = "(1000)" },
    }) |cs| {
        var st = Stepper.init(1000, cs.cur);
        st.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 1 });
        var s = try Surface.init(testing.allocator, 40, 1);
        defer s.deinit(testing.allocator);
        st.control.render(&s);
        try testing.expect(rowHas(&s, 0, cs.show));
        try testing.expect(!rowHas(&s, 0, cs.hide));
    }
    // a strip that fits is drawn whole, from step 1
    var small = Stepper.init(3, 2);
    small.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 1 });
    var s = try Surface.init(testing.allocator, 40, 1);
    defer s.deinit(testing.allocator);
    small.control.render(&s);
    try testing.expect(rowHas(&s, 0, "(1) - (2) - [3]"));
}
