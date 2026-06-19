//! `TextInput` — a single-line editable text field (the WPF TextBox / win32 EDIT / GTK Entry equivalent).
//!
//! **Buffer model**: owns a fixed-capacity inline byte buffer (`buf: [cap]u8` where `cap` is the comptime
//! parameter, default 256 via the `TextInput` alias). No heap allocation — the control is self-contained
//! and stack-placeable. A caller that needs a different capacity uses `TextInputTyped(N)` directly.
//! The buffer stores raw UTF-8; edits maintain byte alignment at the caret.
//!
//! **Reactivity**: `on_change` callback (the same model as `Checkbox`). `TextInput` is an *output* source
//! (user types → data flows out), so a pull-side inbound `Signal` would be backwards. An outbound
//! `Signal([]const u8)` write-through is supported via `bindOutput`: every edit calls `sig.set(text)`,
//! so any control bound to that signal auto-invalidates. Both hooks may coexist.
//!
//! **Semantic face**: `role = .field`, focusable (`on_key` set), renders text + a visible "|" caret when
//! focused. Consumes `s.theme` for colors (fg unfocused / accent focused). Maps to `WidgetKind.edit`.
//!
//! **Key bindings**: printable Unicode scalars insert at caret (UTF-8 encoded); Backspace (^H / 0x7F)
//! deletes one scalar left; virtual Left (0xF004) / Right (0xF005) move caret; Home (0xF006) / End
//! (0xF007) jump to bounds. Enter, Tab, Escape are NOT consumed so a FocusRing can act on them.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;

/// A single-line editable text field with an inline fixed-capacity UTF-8 buffer.
/// Use the `TextInput` alias for the common 256-byte case.
pub fn TextInputTyped(comptime cap: usize) type {
    return struct {
        const Self = @This();

        control: Control,
        /// Inline byte buffer. Always valid UTF-8 at character boundaries.
        buf: [cap]u8 = undefined,
        /// Number of valid bytes currently in `buf`.
        len: usize = 0,
        /// Caret byte position (0 ≤ caret ≤ len). Always at a UTF-8 sequence boundary.
        caret: usize = 0,
        /// Per-instance foreground override; `.default` ⇒ use `s.theme.color(.fg)`.
        fg: Color = .default,
        /// Optional callback fired on every edit. Receives the current text slice.
        on_change: ?*const fn (*Control, text: []const u8, ctx: ?*anyopaque) void = null,
        /// Optional outbound signal. Every edit calls `out_sig.set(current_text)`.
        out_sig: ?*Signal([]const u8) = null,

        const vtable = Control.VTable{
            .measure = measureFn,
            .arrange = arrangeFn,
            .render = renderFn,
            .children = childrenFn,
            .widget = widgetFn,
        };

        fn widgetFn(c: *const Control) core.NativeWidget {
            const self: *const Self = @fieldParentPtr("control", c);
            return .{ .kind = .edit, .text = self.slice() };
        }

        /// Initialise with an empty buffer.
        pub fn init() Self {
            return .{
                .control = .{
                    .vtable = &vtable,
                    .role = .field,
                    .on_key = onKey,
                },
            };
        }

        /// Current text content as a const slice into the inline buffer.
        pub fn slice(self: anytype) []const u8 {
            return self.buf[0..self.len];
        }

        /// Replace the whole text (silent load — no callbacks fired). Clamps to `cap`. Caret → end.
        pub fn setText(self: *Self, text: []const u8) void {
            self.len = @min(text.len, cap);
            @memcpy(self.buf[0..self.len], text[0..self.len]);
            self.caret = self.len;
            self.control.invalidate(.visual);
        }

        /// Wire an outbound signal: future edits call `sig.set(current_text)`.
        pub fn bindOutput(self: *Self, sig: *Signal([]const u8)) void {
            self.out_sig = sig;
        }

        // ── editing primitives ──────────────────────────────────────────────────────────────────────

        /// Insert UTF-8 encoded bytes at the caret. Clamps silently when the buffer is full.
        fn insertAt(self: *Self, encoded: []const u8) void {
            if (self.len + encoded.len > cap) return;
            if (self.caret < self.len) {
                const tail = self.len - self.caret;
                std.mem.copyBackwards(u8, self.buf[self.caret + encoded.len ..][0..tail], self.buf[self.caret..][0..tail]);
            }
            @memcpy(self.buf[self.caret..][0..encoded.len], encoded);
            self.len += encoded.len;
            self.caret += encoded.len;
            self.notifyChange();
        }

        /// Delete one UTF-8 scalar immediately left of the caret (Backspace).
        fn deleteLeft(self: *Self) void {
            if (self.caret == 0) return;
            var pos = self.caret - 1;
            while (pos > 0 and (self.buf[pos] & 0xC0) == 0x80) pos -= 1;
            const seq_len = self.caret - pos;
            const tail = self.len - self.caret;
            if (tail > 0)
                std.mem.copyForwards(u8, self.buf[pos..][0..tail], self.buf[self.caret..][0..tail]);
            self.len -= seq_len;
            self.caret = pos;
            self.notifyChange();
        }

        /// Move caret one UTF-8 scalar left. Returns false if already at start (key not consumed).
        fn caretLeft(self: *Self) bool {
            if (self.caret == 0) return false;
            var pos = self.caret - 1;
            while (pos > 0 and (self.buf[pos] & 0xC0) == 0x80) pos -= 1;
            self.caret = pos;
            self.control.invalidate(.visual);
            return true;
        }

        /// Move caret one UTF-8 scalar right. Returns false if already at end (key not consumed).
        fn caretRight(self: *Self) bool {
            if (self.caret >= self.len) return false;
            const first = self.buf[self.caret];
            const seq: usize = if (first < 0x80) 1 else if (first < 0xE0) 2 else if (first < 0xF0) 3 else 4;
            self.caret = @min(self.caret + seq, self.len);
            self.control.invalidate(.visual);
            return true;
        }

        fn notifyChange(self: *Self) void {
            self.control.invalidate(.visual);
            const text = self.slice();
            if (self.on_change) |h| h(&self.control, text, self.control.ctx);
            if (self.out_sig) |s| s.set(text);
        }

        // ── vtable implementations ──────────────────────────────────────────────────────────────────

        fn onKey(c: *Control, key: u21) bool {
            const self: *Self = @fieldParentPtr("control", c);
            return switch (key) {
                '\x08', '\x7F' => blk: { // Backspace (^H) and DEL
                    self.deleteLeft();
                    break :blk true;
                },
                0xF004 => self.caretLeft(), // Left arrow (prism virtual key)
                0xF005 => self.caretRight(), // Right arrow
                0xF006 => blk: { // Home
                    self.caret = 0;
                    self.control.invalidate(.visual);
                    break :blk true;
                },
                0xF007 => blk: { // End
                    self.caret = self.len;
                    self.control.invalidate(.visual);
                    break :blk true;
                },
                '\r', '\n', '\t', 0x1B => false, // Enter/Tab/Escape: pass through to caller
                else => blk: {
                    // Reject control characters (< 0x20 excluding handled ones above, and C1 0x80-0x9F)
                    if (key < 0x20) break :blk false;
                    if (key >= 0x80 and key < 0xA0) break :blk false;
                    if (key > 0x10FFFF) break :blk false;
                    var enc: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(@intCast(key), &enc) catch break :blk false;
                    self.insertAt(enc[0..n]);
                    break :blk true;
                },
            };
        }

        fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
            const self: *Self = @fieldParentPtr("control", c);
            // Width = content display width + 1 for the caret; minimum 2 so an empty field is visible.
            const content_w = ctx.textWidth(self.slice());
            const w: u16 = @min(@max(content_w +| 1, 2), avail.w);
            return .{ .w = w, .h = if (avail.h == 0) 0 else ctx.line_height };
        }

        fn arrangeFn(c: *Control, final: Rect) void {
            _ = c;
            _ = final;
        }

        fn renderFn(c: *const Control, s: *Surface) void {
            const self: *const Self = @fieldParentPtr("control", c);
            const r = c.rect;
            if (r.w == 0 or r.h == 0) return;
            const end = r.x +| r.w;
            const base: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
            const col: Color = if (c.sem_state.focused) s.theme.color(.accent) else base;
            const x_after = render.drawText(s, r.x, r.y, end, self.slice(), col);
            // Show the caret when focused and there's still room
            if (c.sem_state.focused and x_after < end) {
                _ = render.drawText(s, x_after, r.y, end, "|", s.theme.color(.accent));
            }
        }

        fn childrenFn(c: *const Control) []const *Control {
            _ = c;
            return &.{};
        }
    };
}

/// Default TextInput with a 256-byte inline buffer.
pub const TextInput = TextInputTyped(256);

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "TextInput: maps to WidgetKind.edit" {
    var ti = TextInput.init();
    const wgt = ti.control.vtable.widget.?(&ti.control);
    try testing.expectEqual(core.WidgetKind.edit, wgt.kind);
}

test "TextInput: inserts printable chars at caret, caret advances" {
    var ti = TextInput.init();
    _ = ti.control.on_key.?(&ti.control, 'H');
    _ = ti.control.on_key.?(&ti.control, 'i');
    try testing.expectEqualStrings("Hi", ti.slice());
    try testing.expectEqual(@as(usize, 2), ti.caret);
}

test "TextInput: Backspace deletes the char left of caret" {
    var ti = TextInput.init();
    _ = ti.control.on_key.?(&ti.control, 'A');
    _ = ti.control.on_key.?(&ti.control, 'B');
    _ = ti.control.on_key.?(&ti.control, 'C');
    _ = ti.control.on_key.?(&ti.control, '\x08');
    try testing.expectEqualStrings("AB", ti.slice());
    try testing.expectEqual(@as(usize, 2), ti.caret);
}

test "TextInput: Left/Right move caret; Home/End jump to bounds" {
    var ti = TextInput.init();
    _ = ti.control.on_key.?(&ti.control, 'A');
    _ = ti.control.on_key.?(&ti.control, 'B');
    _ = ti.control.on_key.?(&ti.control, 'C');
    // caret == 3
    try testing.expect(ti.control.on_key.?(&ti.control, 0xF004)); // Left: consumed, caret=2
    try testing.expectEqual(@as(usize, 2), ti.caret);
    try testing.expect(ti.control.on_key.?(&ti.control, 0xF005)); // Right: consumed, caret=3
    try testing.expectEqual(@as(usize, 3), ti.caret);
    _ = ti.control.on_key.?(&ti.control, 0xF006); // Home → caret=0
    try testing.expectEqual(@as(usize, 0), ti.caret);
    _ = ti.control.on_key.?(&ti.control, 0xF007); // End → caret=len
    try testing.expectEqual(@as(usize, 3), ti.caret);
}

test "TextInput: Left at start returns false (not consumed)" {
    var ti = TextInput.init();
    // caret=0 already
    try testing.expect(!ti.control.on_key.?(&ti.control, 0xF004));
}

test "TextInput: Right at end returns false (not consumed)" {
    var ti = TextInput.init();
    _ = ti.control.on_key.?(&ti.control, 'A');
    // caret=1=len
    try testing.expect(!ti.control.on_key.?(&ti.control, 0xF005));
}

test "TextInput: insert in the middle (non-end caret)" {
    var ti = TextInput.init();
    _ = ti.control.on_key.?(&ti.control, 'A');
    _ = ti.control.on_key.?(&ti.control, 'C');
    _ = ti.control.on_key.?(&ti.control, 0xF004); // Left → caret=1
    _ = ti.control.on_key.?(&ti.control, 'B'); // insert 'B' at 1
    try testing.expectEqualStrings("ABC", ti.slice());
    try testing.expectEqual(@as(usize, 2), ti.caret);
}

test "TextInput: Enter and Tab are not consumed" {
    var ti = TextInput.init();
    try testing.expect(!ti.control.on_key.?(&ti.control, '\r'));
    try testing.expect(!ti.control.on_key.?(&ti.control, '\t'));
}

var test_change_text_buf: [256]u8 = undefined;
var test_change_text_len: usize = 0;
var test_change_count: u32 = 0;
fn testOnChange(_: *Control, text: []const u8, _: ?*anyopaque) void {
    test_change_count += 1;
    test_change_text_len = text.len;
    @memcpy(test_change_text_buf[0..text.len], text);
}
fn lastChangeText() []const u8 {
    return test_change_text_buf[0..test_change_text_len];
}

test "TextInput: on_change fires on insert and delete, carries current text" {
    test_change_count = 0;
    var ti = TextInput.init();
    ti.on_change = testOnChange;
    _ = ti.control.on_key.?(&ti.control, 'X');
    try testing.expectEqual(@as(u32, 1), test_change_count);
    try testing.expectEqualStrings("X", lastChangeText());
    _ = ti.control.on_key.?(&ti.control, '\x08');
    try testing.expectEqual(@as(u32, 2), test_change_count);
    try testing.expectEqualStrings("", lastChangeText());
}

test "TextInput: out_sig write-through fires on edit" {
    var sig = Signal([]const u8).init("");
    var ti = TextInput.init();
    ti.bindOutput(&sig);
    _ = ti.control.on_key.?(&ti.control, 'Z');
    try testing.expectEqualStrings("Z", sig.get());
    _ = ti.control.on_key.?(&ti.control, '\x08');
    try testing.expectEqualStrings("", sig.get());
}

test "TextInput: renders text, caret visible when focused" {
    var ti = TextInput.init();
    _ = ti.control.on_key.?(&ti.control, 'A');
    _ = ti.control.on_key.?(&ti.control, 'B');
    _ = ti.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    // unfocused: text only, no caret
    ti.control.sem_state.focused = false;
    ti.control.render(&s);
    try testing.expectEqualStrings("A", s.at(0, 0).glyph());
    try testing.expectEqualStrings("B", s.at(1, 0).glyph());
    // focused: caret "|" appears after text
    ti.control.sem_state.focused = true;
    ti.control.render(&s);
    try testing.expectEqualStrings("A", s.at(0, 0).glyph());
    try testing.expectEqualStrings("B", s.at(1, 0).glyph());
    try testing.expectEqualStrings("|", s.at(2, 0).glyph());
}

test "TextInput: setText replaces content, caret moves to end" {
    var ti = TextInput.init();
    ti.setText("hello");
    try testing.expectEqualStrings("hello", ti.slice());
    try testing.expectEqual(@as(usize, 5), ti.caret);
}

test "TextInput: measures width = content + 1 caret, minimum 2" {
    var ti = TextInput.init(); // empty
    const d = ti.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 2), d.w); // min 2 (caret room)
    _ = ti.control.on_key.?(&ti.control, 'A');
    _ = ti.control.on_key.?(&ti.control, 'B');
    const d2 = ti.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 3), d2.w); // "AB" (2) + 1 caret = 3
}

test "TextInput: theme drives colors — focused ⇒ accent, unfocused ⇒ fg" {
    var ti = TextInput.init();
    _ = ti.control.on_key.?(&ti.control, 'A');
    _ = ti.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    ti.control.sem_state.focused = false;
    ti.control.render(&s);
    try testing.expectEqual(core.Color.green, s.at(0, 0).fg); // default theme fg = green
    ti.control.sem_state.focused = true;
    ti.control.render(&s);
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg); // default theme accent = yellow
}
