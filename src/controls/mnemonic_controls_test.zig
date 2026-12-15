//! Mnemonics on the labelled leaf controls (M3, 01M9V871D): Button, Checkbox, RadioButton take `&`-marked labels
//! (stripped text, the underline cue, the measured width, `&&`, the opt-out) and answer Alt+letter through
//! `routeLoopKey`; a TextBlock that opts in is a caption whose chord focuses the next field.

const std = @import("std");
const testing = std.testing;
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const input = @import("../input/input.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelSurface = pixel_surface.PixelSurface;
const PixelPainter = pixel_surface.PixelPainter;
const Surface = core.Surface;
const Control = core.Control;
const Keystroke = core.Keystroke;
const semantic = @import("../semantic/semantic.zig");
const semantic_text = semantic;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Button = @import("button.zig").Button;
const Checkbox = @import("checkbox.zig").Checkbox;
const RadioButton = @import("radio_button.zig").RadioButton;
const TextBlock = @import("text_block.zig").TextBlock;
const StackPanel = @import("panels/panels.zig").StackPanel;

fn alt(k: input.Key) Keystroke {
    return Keystroke.with(k, .{ .alt = true });
}

/// Lay `c` out alone on a `w`x1 cell surface and draw it.
fn drawCell(c: *Control, s: *Surface) void {
    _ = c.measure(.{ .w = s.w, .h = 1 }, core.layout.cell);
    c.arrange(.{ .x = 0, .y = 0, .w = s.w, .h = 1 });
    c.render(s);
}

fn cellText(s: *const Surface, buf: []u8) []const u8 {
    var n: usize = 0;
    var x: u16 = 0;
    while (x < s.w) : (x += 1) {
        const g = s.at(x, 0).glyph();
        @memcpy(buf[n .. n + g.len], g);
        n += g.len;
    }
    return std.mem.trimEnd(u8, buf[0..n], " ");
}

var fired: u32 = 0;
var fired_caps: u32 = 0;
fn bump(_: *Control, _: ?*anyopaque) void {
    fired += 1;
}
const secret: core.Cap = @fromBackingInt(@intCast(7));

// ── Button ──

test "mnemonic Button: cell shows the stripped label, underlines the mnemonic, measures without the &" {
    var b = Button.init("&Save", &.{});
    var s = try Surface.init(testing.allocator, 12, 1);
    defer s.deinit(testing.allocator);
    drawCell(&b.control, &s);
    try testing.expectEqual(@as(u16, 8), b.control.desired.w); // "[ Save ]"
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("[ Save ]", cellText(&s, &buf));
    try testing.expect(s.at(2, 0).underline); // the S
    try testing.expect(!s.at(3, 0).underline);
}

test "mnemonic Button: && is a literal ampersand, with no cue" {
    var b = Button.init("Save && Exit", &.{});
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    drawCell(&b.control, &s);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("[ Save & Exit ]", cellText(&s, &buf));
    try testing.expectEqual(@as(u16, 15), b.control.desired.w);
    var x: u16 = 0;
    while (x < s.w) : (x += 1) try testing.expect(!s.at(x, 0).underline);
}

test "mnemonic Button: flag off shows the raw label" {
    var b = Button.init("&Save", &.{});
    b.control.mnemonics = false;
    var s = try Surface.init(testing.allocator, 12, 1);
    defer s.deinit(testing.allocator);
    drawCell(&b.control, &s);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("[ &Save ]", cellText(&s, &buf));
    try testing.expectEqual(@as(u16, 9), b.control.desired.w);
    var x: u16 = 0;
    while (x < s.w) : (x += 1) try testing.expect(!s.at(x, 0).underline);
}

test "mnemonic Button: pixel paint strips the label, underlines the mnemonic glyph, measures narrower" {
    var marked = Button.init("&Save", &.{});
    var raw = Button.init("&Save", &.{});
    raw.control.mnemonics = false;
    const pctx = pxt.nativeCtx(8);
    const dm = marked.control.measure(.{ .w = 200, .h = 40 }, pctx);
    const dr = raw.control.measure(.{ .w = 200, .h = 40 }, pctx);
    try testing.expect(dm.w < dr.w);

    var ps_m = try PixelSurface.init(testing.allocator, 120, 24);
    defer ps_m.deinit(testing.allocator);
    var ps_n = try PixelSurface.init(testing.allocator, 120, 24);
    defer ps_n.deinit(testing.allocator);
    ps_n.mnemonic_cues = false;
    for ([_]*PixelSurface{ &ps_m, &ps_n }) |ps| {
        marked.control.rect = .{ .x = 0, .y = 0, .w = 100, .h = 24 };
        var painter = PixelPainter.init(ps, .{ .x = 0, .y = 0, .w = 120, .h = 24 });
        marked.control.paint(&painter, marked.control.rect, &pxt.native_theme);
    }
    // cues on vs off differ only by the underline row: the cue is real, and the text is the same stripped text.
    var diff: u32 = 0;
    var y: u32 = 0;
    while (y < 24) : (y += 1) {
        var x: u32 = 0;
        while (x < 120) : (x += 1) {
            if (ps_m.get(x, y) != ps_n.get(x, y)) diff += 1;
        }
    }
    try testing.expect(diff > 0);
    // and the raw label is wider than the stripped one on screen: the "&" glyph is not drawn
    var ps_r = try PixelSurface.init(testing.allocator, 120, 24);
    defer ps_r.deinit(testing.allocator);
    raw.control.rect = .{ .x = 0, .y = 0, .w = 100, .h = 24 };
    var pr = PixelPainter.init(&ps_r, .{ .x = 0, .y = 0, .w = 120, .h = 24 });
    raw.control.paint(&pr, raw.control.rect, &pxt.native_theme);
    try testing.expect(!std.mem.eql(u32, ps_r.pixels, ps_n.pixels));
}

test "mnemonic Button: Alt+letter through routeLoopKey invokes with the keyboard's caps" {
    const overlay = @import("../render/overlay.zig");
    fired = 0;
    var gated = Button.init("&Go", &.{.{ .verb = .invoke, .cap = secret, .handler = bump }});
    var other = Button.init("&Other", &.{});
    var kids = [_]*Control{ &gated.control, &other.control };
    var root = StackPanel.init(&kids);
    for (kids) |k| k.parent = &root.control;
    var ring = input.FocusRing.init(&kids);
    // no cap held: the chord is taken (focus moves, nothing fires)
    try testing.expectEqual(overlay.LoopKey.handled, overlay.routeLoopKey(null, null, &ring, alt(.g), false));
    try testing.expectEqual(@as(u32, 0), fired);
    gated.invoke_caps = .{ .held = &.{secret} };
    try testing.expectEqual(overlay.LoopKey.handled, overlay.routeLoopKey(null, null, &ring, alt(.g), false));
    try testing.expectEqual(@as(u32, 1), fired);
    try testing.expect(gated.control.focused);
    try testing.expectEqual(overlay.LoopKey.declined, overlay.routeLoopKey(null, null, &ring, alt(.q), false));
}

// ── Checkbox ──

test "mnemonic Checkbox: stripped, underlined, measured, && literal, flag off raw" {
    var cb = Checkbox.init("Wra&p", false);
    var s = try Surface.init(testing.allocator, 12, 1);
    defer s.deinit(testing.allocator);
    drawCell(&cb.control, &s);
    var bare = Checkbox.init("", false);
    drawCell(&bare.control, &s);
    const pre = bare.control.desired.w; // the box prefix
    var s_cb = try Surface.init(testing.allocator, 12, 1);
    defer s_cb.deinit(testing.allocator);
    drawCell(&cb.control, &s_cb);
    try testing.expectEqual(pre + 4, cb.control.desired.w);
    try testing.expect(s_cb.at(pre + 3, 0).underline); // the p
    try testing.expect(!s_cb.at(pre + 2, 0).underline);

    var amp = Checkbox.init("A && B", false);
    drawCell(&amp.control, &s);
    try testing.expectEqual(pre + 5, amp.control.desired.w);

    var off = Checkbox.init("Wra&p", false);
    off.control.mnemonics = false;
    var s_off = try Surface.init(testing.allocator, 12, 1);
    defer s_off.deinit(testing.allocator);
    drawCell(&off.control, &s_off);
    try testing.expectEqual(pre + 5, off.control.desired.w);
    try testing.expect(!s_off.at(pre + 3, 0).underline);
}

test "mnemonic Checkbox: pixel label is stripped and underlined" {
    var cb = Checkbox.init("&On", false);
    var raw = Checkbox.init("&On", false);
    raw.control.mnemonics = false;
    const pctx = pxt.nativeCtx(8);
    try testing.expect(cb.control.measure(.{ .w = 200, .h = 40 }, pctx).w < raw.control.measure(.{ .w = 200, .h = 40 }, pctx).w);
    var ps_y = try PixelSurface.init(testing.allocator, 80, 16);
    defer ps_y.deinit(testing.allocator);
    var ps_n = try PixelSurface.init(testing.allocator, 80, 16);
    defer ps_n.deinit(testing.allocator);
    ps_n.mnemonic_cues = false;
    for ([_]*PixelSurface{ &ps_y, &ps_n }) |ps| {
        cb.control.rect = .{ .x = 0, .y = 0, .w = 80, .h = 16 };
        var painter = PixelPainter.init(ps, .{ .x = 0, .y = 0, .w = 80, .h = 16 });
        cb.control.paint(&painter, cb.control.rect, &pxt.native_theme);
    }
    try testing.expect(!std.mem.eql(u32, ps_y.pixels, ps_n.pixels));
}

test "mnemonic Checkbox: Alt+letter toggles with the keyboard's caps" {
    const overlay = @import("../render/overlay.zig");
    var cb = Checkbox.init("&Wrap", false);
    var other = Checkbox.init("&Other", false);
    var kids = [_]*Control{ &other.control, &cb.control };
    var root = StackPanel.init(&kids);
    for (kids) |k| k.parent = &root.control;
    var ring = input.FocusRing.init(&kids);
    try testing.expectEqual(overlay.LoopKey.handled, overlay.routeLoopKey(null, null, &ring, alt(.w), false));
    try testing.expect(cb.isChecked());
    try testing.expect(cb.control.focused);
    try testing.expect(!other.isChecked());
}

// ── RadioButton ──

test "mnemonic RadioButton: stripped, underlined, measured, && literal, flag off raw" {
    var g = Signal(usize).init(0);
    var rb = RadioButton.init("&Blue", 1, &g);
    var s = try Surface.init(testing.allocator, 12, 1);
    defer s.deinit(testing.allocator);
    drawCell(&rb.control, &s);
    try testing.expectEqual(@as(u16, 4 + 4), rb.control.desired.w);
    try testing.expect(s.at(4, 0).underline);
    try testing.expect(!s.at(5, 0).underline);

    var amp = RadioButton.init("A && B", 1, &g);
    drawCell(&amp.control, &s);
    try testing.expectEqual(@as(u16, 4 + 5), amp.control.desired.w);

    var off = RadioButton.init("&Blue", 1, &g);
    off.control.mnemonics = false;
    drawCell(&off.control, &s);
    try testing.expectEqual(@as(u16, 4 + 5), off.control.desired.w);
    try testing.expect(!s.at(4, 0).underline);
}

test "mnemonic RadioButton: pixel label is stripped and underlined" {
    var g = Signal(usize).init(0);
    var rb = RadioButton.init("&On", 1, &g);
    var ps_y = try PixelSurface.init(testing.allocator, 80, 16);
    defer ps_y.deinit(testing.allocator);
    var ps_n = try PixelSurface.init(testing.allocator, 80, 16);
    defer ps_n.deinit(testing.allocator);
    ps_n.mnemonic_cues = false;
    for ([_]*PixelSurface{ &ps_y, &ps_n }) |ps| {
        rb.control.rect = .{ .x = 0, .y = 0, .w = 80, .h = 16 };
        var painter = PixelPainter.init(ps, .{ .x = 0, .y = 0, .w = 80, .h = 16 });
        rb.control.paint(&painter, rb.control.rect, &pxt.native_theme);
    }
    try testing.expect(!std.mem.eql(u32, ps_y.pixels, ps_n.pixels));
}

test "mnemonic RadioButton: Alt+letter selects it" {
    const overlay = @import("../render/overlay.zig");
    var g = Signal(usize).init(0);
    var a = RadioButton.init("&Red", 0, &g);
    var b = RadioButton.init("&Blue", 1, &g);
    var kids = [_]*Control{ &a.control, &b.control };
    var root = StackPanel.init(&kids);
    for (kids) |k| k.parent = &root.control;
    var ring = input.FocusRing.init(&kids);
    try testing.expectEqual(overlay.LoopKey.handled, overlay.routeLoopKey(null, null, &ring, alt(.b), false));
    try testing.expectEqual(@as(usize, 1), g.get());
    try testing.expect(b.control.focused);
}

// ── TextBlock ──

test "mnemonic TextBlock: off by default (raw), opt-in strips and underlines" {
    var tb = TextBlock.init("&Name");
    var s = try Surface.init(testing.allocator, 8, 1);
    defer s.deinit(testing.allocator);
    drawCell(&tb.control, &s);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("&Name", cellText(&s, &buf));
    try testing.expectEqual(@as(u16, 5), tb.control.desired.w);

    tb.control.mnemonics = true;
    drawCell(&tb.control, &s);
    try testing.expectEqual(@as(u16, 4), tb.control.desired.w);
    var s2 = try Surface.init(testing.allocator, 8, 1);
    defer s2.deinit(testing.allocator);
    drawCell(&tb.control, &s2);
    try testing.expectEqualStrings("Name", cellText(&s2, &buf));
    try testing.expect(s2.at(0, 0).underline);
    try testing.expect(!s2.at(1, 0).underline);

    var amp = TextBlock.init("R&&D");
    amp.control.mnemonics = true;
    drawCell(&amp.control, &s2);
    try testing.expectEqual(@as(u16, 3), amp.control.desired.w);
}

test "mnemonic TextBlock: a caption's chord focuses the field after it" {
    const overlay = @import("../render/overlay.zig");
    var first = Button.init("First", &.{});
    var cap = TextBlock.init("&Name");
    cap.control.mnemonics = true;
    var field = Button.init("Field", &.{});
    var kids = [_]*Control{ &first.control, &cap.control, &field.control };
    var root = StackPanel.init(&kids);
    for (kids) |k| k.parent = &root.control;
    var ring_items = [_]*Control{ &first.control, &field.control };
    var ring = input.FocusRing.init(&ring_items);
    try testing.expectEqual(overlay.LoopKey.handled, overlay.routeLoopKey(null, null, &ring, alt(.n), false));
    try testing.expect(field.control.focused);
}

test "mnemonic: a labelled control's semantic name is its stripped label" {
    var b = Button.init("&Save", &.{});
    var v = semantic.SemanticText{};
    semantic.semanticView(&b.control, .{ .host_focused = true, .overlay = null }, &v);
    try testing.expectEqualStrings("button \"Save\"\n", v.slice());
}

// ── long labels: no cap, no buffer ──

const as_300: [300]u8 = @splat('a');
const bs_299: [299]u8 = @splat('b');
const long_label: []const u8 = &(as_300 ++ "&".* ++ bs_299); // 600 bytes, 599 visible, the mnemonic is the first b

fn countInk(s: *const Surface) usize {
    var n: usize = 0;
    var y: u16 = 0;
    while (y < s.h) : (y += 1) {
        var x: u16 = 0;
        while (x < s.w) : (x += 1) {
            if (!std.mem.eql(u8, s.at(x, y).glyph(), " ")) n += 1;
        }
    }
    return n;
}

test "mnemonic TextBlock: a 600-byte label measures, draws and projects all 599 visible bytes" {
    var tb = TextBlock.init(long_label);
    tb.control.mnemonics = true;
    var s = try Surface.init(testing.allocator, 700, 1);
    defer s.deinit(testing.allocator);
    drawCell(&tb.control, &s);
    try testing.expectEqual(@as(u16, 599), tb.control.desired.w);
    try testing.expectEqual(@as(usize, 599), countInk(&s));
    try testing.expect(s.at(300, 0).underline);
    try testing.expectEqualStrings("b", s.at(598, 0).glyph());

    // wrapped: every byte lands on some row, the underline too
    tb.wrap = true;
    var sw = try Surface.init(testing.allocator, 100, 8);
    defer sw.deinit(testing.allocator);
    _ = tb.control.measure(.{ .w = 100, .h = 8 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 6), tb.control.desired.h);
    tb.control.arrange(.{ .x = 0, .y = 0, .w = 100, .h = 6 });
    tb.control.render(&sw);
    try testing.expectEqual(@as(usize, 599), countInk(&sw));
    try testing.expect(sw.at(0, 3).underline); // byte 300 starts row 3

    // projected: the semantic name is the whole stripped label
    var v = semantic_text.SemanticText{};
    semantic.semanticView(&tb.control, .{ .host_focused = true, .overlay = null }, &v);
    const want = "label \"" ++ as_300 ++ bs_299 ++ "\"\n";
    try testing.expectEqualStrings(want, v.slice());
}

test "mnemonic TextBlock: a long label's pixel measure and paint cover the whole stripped text" {
    var tb = TextBlock.init(long_label);
    tb.control.mnemonics = true;
    var raw = TextBlock.init(long_label);
    const pctx = pxt.nativeCtx(8);
    const dm = tb.control.measure(.{ .w = 60000, .h = 40 }, pctx);
    const dr = raw.control.measure(.{ .w = 60000, .h = 40 }, pctx);
    try testing.expectEqual(dr.w - 1, dm.w); // exactly one glyph (the '&') narrower: nothing cut
}
