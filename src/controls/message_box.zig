//! `message_box` — a backend-NEUTRAL modal-message concept. The idea: ask the user a short question with
//! a fixed button set + an icon, get back which button they chose. This is deliberately NOT a `Control`
//! in the retained tree — a message box is a transient *modal interaction*, not a node you lay out and
//! keep; the neutral API is a value request (`Request`) and a value answer (`Result`). Each backend maps
//! it to its native modal: win32 → `MessageBoxW` (the OS draws + runs its own modal loop), a cell/terminal
//! backend → a drawn box + a focus-ring over its buttons (the `cell` renderer here sketches the draw half;
//! the modal input loop is a noted follow-on). The point of the split is that the SAME `Request`/`Result`
//! drives any backend — so an agent (the semantic face) and the keyboard and the mouse all answer the same
//! question, and a future GTK/Cocoa backend maps the same neutral shape.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const unicode = @import("../text/unicode.zig");
const Surface = core.Surface;
const Color = core.Color;
const box_chrome = @import("box_chrome.zig");
const box = box_chrome.box;

/// The fixed button sets a modal may offer. Kept SMALL + closed (the recurring real choices) so every
/// backend can map all of them; a free-form custom-button modal is a deliberate non-goal of this concept
/// (that's a regular window with buttons, which the retained tree already does).
pub const Buttons = enum { ok, ok_cancel, yes_no, yes_no_cancel };

/// The advisory icon — semantic severity, not a bitmap choice. A cell backend maps it to a glyph + the
/// theme's color token (info→accent, warning→danger-ish, error→danger); win32 maps it to the MB_ICON* flag.
pub const Icon = enum { none, info, warning, err };

/// The neutral answer: which button the user chose. `closed` is the modal being dismissed without a button
/// (Esc / the window's close box) — distinct from `cancel`, which is an explicit Cancel press, so a caller
/// can tell "declined" from "abandoned" if it cares (most treat both as not-OK).
pub const Result = enum { ok, cancel, yes, no, closed };

/// A modal request: the value a caller hands a backend's `messageBox`. Title + body text + the button set
/// + the icon. No geometry — the backend sizes the modal.
pub const Request = struct {
    title: []const u8,
    text: []const u8,
    buttons: Buttons = .ok,
    icon: Icon = .none,
};

/// The buttons a `Buttons` set presents, left→right, as neutral `Result`s. The default (first/Enter) is the
/// first entry; the cancel-equivalent (Esc / close box ⇒ `Result.closed` maps to) is the last. A backend
/// walks this to lay out / order its native buttons, and the cell renderer draws them in this order.
pub fn buttonResults(b: Buttons) []const Result {
    return switch (b) {
        .ok => &.{.ok},
        .ok_cancel => &.{ .ok, .cancel },
        .yes_no => &.{ .yes, .no },
        .yes_no_cancel => &.{ .yes, .no, .cancel },
    };
}

/// The label a neutral button result carries (what a backend that draws its own buttons paints). win32's
/// MessageBoxW labels these itself from the MB_* style, so this is for the cell/terminal backend + tests.
pub fn buttonLabel(r: Result) []const u8 {
    return switch (r) {
        .ok => "OK",
        .cancel => "Cancel",
        .yes => "Yes",
        .no => "No",
        .closed => "", // never a drawn button — it's the "dismissed" sentinel
    };
}

/// A single advisory glyph for an icon severity (ASCII-7 safe: works in every glyph tier). `none` ⇒ no
/// leading glyph. The cell renderer prefixes the title with this; a richer tier could swap in a symbol.
pub fn iconGlyph(i: Icon) []const u8 {
    return switch (i) {
        .none => "",
        .info => "(i)",
        .warning => "/!\\",
        .err => "[X]",
    };
}

/// The color token an icon severity inks in (resolved against the surface theme by the cell renderer).
fn iconToken(i: Icon) core.ColorToken {
    return switch (i) {
        .none, .info => .accent,
        .warning => .danger,
        .err => .danger,
    };
}

/// The cell/terminal EQUIVALENT (the draw half): render a modal box for `req` into `s`, centered, with a
/// bordered frame, the icon+title line, the body text, and the button row drawn left→right with the
/// `focused`-th button highlighted in the theme accent. This proves the concept is backend-neutral — the
/// same `Request` that win32 hands `MessageBoxW` draws here. The full terminal modal *input* loop (route
/// arrows/Tab over the buttons, Enter = focused, Esc = closed, return a `Result`) is a noted follow-on;
/// this is the present + a pure `resultAt` helper a loop would call.
///
/// Returns the drawn frame rect (so a follow-on input loop can hit-test mouse clicks against the buttons).
pub fn renderModal(s: *Surface, req: Request, focused: usize) core.Rect {
    const results = buttonResults(req.buttons);
    // Width: the widest of {icon+title, body, the button row}, clamped to the surface. Height is fixed:
    // border(2) + title + blank + body + blank + button row.
    const ig = iconGlyph(req.icon);
    const title_w: u16 = unicode.displayWidth(ig) +| (if (ig.len > 0) @as(u16, 1) else 0) +| unicode.displayWidth(req.title);
    const body_w = unicode.displayWidth(req.text);
    var btn_w: u16 = 0;
    for (results, 0..) |r, i| {
        btn_w +|= @intCast(buttonLabel(r).len + 2); // "[Label]"
        if (i + 1 < results.len) btn_w +|= 1; // a gap between buttons
    }
    const inner = @max(@max(title_w, body_w), btn_w);
    const box_w: u16 = @min(s.w, inner +| 4); // +2 border, +2 interior pad
    const box_h: u16 = 7;
    const x0: u16 = (s.w -| box_w) / 2;
    const y0: u16 = (s.h -| box_h) / 2;
    const frame = core.Rect{ .x = x0, .y = y0, .w = box_w, .h = box_h };
    if (box_w < 4) return frame; // no room for the border + interior pad: draw nothing (the arithmetic below needs it)

    const border = s.theme.color(.border);
    const fg = s.theme.color(.fg);
    const bg = s.theme.color(.bg);
    drawBox(s, frame, border, bg);

    const ix = x0 + 2;
    // title row (icon prefix inks the severity token; the title in fg)
    var tx = ix;
    if (ig.len > 0) {
        tx = render.drawText(s, tx, y0 + 1, x0 + box_w - 1, ig, s.theme.color(iconToken(req.icon)));
        tx += 1;
    }
    _ = render.drawText(s, tx, y0 + 1, x0 + box_w - 1, req.title, fg);
    // body row
    _ = render.drawText(s, ix, y0 + 3, x0 + box_w - 1, req.text, fg);
    // button row
    var bx = ix;
    for (results, 0..) |r, i| {
        const lbl = buttonLabel(r);
        const col: Color = if (i == focused) s.theme.color(.accent) else fg;
        bx = render.drawText(s, bx, y0 + 5, x0 + box_w - 1, "[", col);
        bx = render.drawText(s, bx, y0 + 5, x0 + box_w - 1, lbl, col);
        bx = render.drawText(s, bx, y0 + 5, x0 + box_w - 1, "]", col);
        bx += 1;
    }
    return frame;
}

/// What a modal input loop returns when the `focused`-th button is activated (Enter / click). A pure
/// mapping, so the loop and tests agree. Out-of-range focus ⇒ `closed` (defensive).
pub fn resultAt(buttons: Buttons, focused: usize) Result {
    const results = buttonResults(buttons);
    if (focused >= results.len) return .closed;
    return results[focused];
}

/// Move button focus by `delta` (+1 next, -1 prev), wrapping within the button count.
/// Returns the new focused index.  Degenerate (zero buttons) ⇒ 0.
pub fn moveFocus(buttons: Buttons, current: usize, delta: isize) usize {
    const n: usize = buttonResults(buttons).len;
    if (n == 0) return 0;
    const ni: isize = @mod(@as(isize, @intCast(current)) + delta, @as(isize, @intCast(n)));
    return @intCast(ni);
}

/// The action a modal input loop should take in response to a keypress.
pub const ModalAction = union(enum) {
    /// Move button focus by this signed delta (+1 next, -1 prev).
    move: isize,
    /// Activate the currently focused button (Enter / Space).
    confirm,
    /// Dismiss the modal without pressing a button (Esc).
    cancel,
    /// Ignore the key (pass through / do nothing).
    ignore,
};

/// Classify a keystroke into a `ModalAction`: Space (text) and Enter confirm, Escape cancels, Tab and the
/// Right/Down arrows move forward, Shift-Tab and the Left/Up arrows move back; every other key is ignored.
/// A named key acts as itself whatever other modifiers are held. Pure: no terminal state read or written.
pub fn classifyKey(ks: Keystroke) ModalAction {
    switch (ks) {
        .text => |cp| return if (cp == ' ') .confirm else .ignore,
        .chord => |c| return switch (c.key) {
            .enter => .confirm,
            .escape => .cancel,
            .tab => .{ .move = if (c.mods.shift) -1 else 1 },
            .arrow_right, .arrow_down => .{ .move = 1 },
            .arrow_left, .arrow_up => .{ .move = -1 },
            else => .ignore,
        },
    }
}

// The actual I/O modal loop (`messageBoxModal`) lives in `backends/terminal.zig` so it can import
// the `Terminal` type without pulling platform I/O into the platform-free library.
// It calls `renderModal`, `classifyKey`, `moveFocus`, and `resultAt` from this file.

/// A cell/framebuffer-backend modal state machine — the non-terminal modal loop counterpart.
///
/// A host that renders to a cell Surface (wave 7 `OverlayLayer`, a framebuffer app, or any non-TTY
/// backend) can drive a message box modal WITHOUT a TTY input loop by:
///
///   1. Creating a `ModalState` from the `Request` it wants to ask.
///   2. Each frame: calling `render(surface)` to paint the box + the current focused button.
///   3. On each user keypress / virtual key: calling `step(key)` — it returns `null` while the modal
///      is open, and a `Result` the moment the user confirms or cancels.
///
/// Design: `ModalState` reuses all the existing pure helpers (`classifyKey`, `moveFocus`, `resultAt`,
/// `renderModal`) — it is purely ADDITIVE. No WidgetKind variant, no retained Control in the tree.
/// The host owns the surface + overlay layer; this struct holds only the transient focus state.
///
/// Example (cell overlay host):
///
///     var ms = ModalState.init(req);
///     // in the event loop:
///     const result = ms.step(key_pressed);
///     ms.render(&surface);           // renders over the host surface at each frame
///     if (result) |r| handleResult(r);
pub const ModalState = struct {
    req: Request,
    /// Index of the currently focused button within `buttonResults(req.buttons)`.
    focused: usize = 0,
    /// True once a result has been produced — prevents double-processing.
    done: bool = false,

    pub fn init(req: Request) ModalState {
        return .{ .req = req };
    }

    /// Render the modal box onto `s`, with the current focused button highlighted.
    /// Idempotent — safe to call every frame while the modal is open.
    pub fn render(self: *const ModalState, s: *Surface) core.Rect {
        return renderModal(s, self.req, self.focused);
    }

    /// Feed a keypress into the state machine. Returns `null` while the modal is open (focus
    /// moved or key ignored). Returns a `Result` on confirm (Enter/Space) or cancel (Esc).
    /// After returning a non-null result, further calls return `.closed` (idempotent).
    pub fn step(self: *ModalState, ks: Keystroke) ?Result {
        if (self.done) return .closed;
        const action = classifyKey(ks);
        switch (action) {
            .move => |delta| {
                self.focused = moveFocus(self.req.buttons, self.focused, delta);
                return null;
            },
            .confirm => {
                self.done = true;
                return resultAt(self.req.buttons, self.focused);
            },
            .cancel => {
                self.done = true;
                return .closed;
            },
            .ignore => return null,
        }
    }

    /// True if the modal has produced a result and is now closed.
    pub fn isDone(self: *const ModalState) bool {
        return self.done;
    }
};

const drawBox = box_chrome.drawBox;

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Buttons → ordered neutral results (default first, cancel-equivalent last)" {
    try testing.expectEqualSlices(Result, &.{.ok}, buttonResults(.ok));
    try testing.expectEqualSlices(Result, &.{ .ok, .cancel }, buttonResults(.ok_cancel));
    try testing.expectEqualSlices(Result, &.{ .yes, .no }, buttonResults(.yes_no));
    try testing.expectEqualSlices(Result, &.{ .yes, .no, .cancel }, buttonResults(.yes_no_cancel));
}

test "resultAt maps a focused index to its button result; out-of-range ⇒ closed" {
    try testing.expectEqual(Result.yes, resultAt(.yes_no_cancel, 0));
    try testing.expectEqual(Result.no, resultAt(.yes_no_cancel, 1));
    try testing.expectEqual(Result.cancel, resultAt(.yes_no_cancel, 2));
    try testing.expectEqual(Result.closed, resultAt(.yes_no_cancel, 3)); // past the end
    try testing.expectEqual(Result.ok, resultAt(.ok, 0));
}

test "button labels + icon glyphs are ASCII-7 safe (every glyph tier)" {
    try testing.expectEqualStrings("OK", buttonLabel(.ok));
    try testing.expectEqualStrings("Cancel", buttonLabel(.cancel));
    try testing.expectEqualStrings("", buttonLabel(.closed)); // sentinel, never drawn
    try testing.expectEqualStrings("", iconGlyph(.none));
    try testing.expect(iconGlyph(.err).len > 0);
}

test "cell renderer: draws a centered bordered modal with the body text + a button row" {
    var s = try Surface.init(testing.allocator, 40, 12);
    defer s.deinit(testing.allocator);
    const req = Request{ .title = "Save?", .text = "Keep changes?", .buttons = .yes_no_cancel, .icon = .warning };
    const frame = renderModal(&s, req, 0);
    // the frame is centered and within bounds
    try testing.expect(frame.w >= 2 and frame.h == 7);
    try testing.expect(frame.x + frame.w <= s.w);
    try testing.expect(frame.y + frame.h <= s.h);
    // the body text appears on its row (row y0+3), starting at the interior x (x0+2)
    const bx = frame.x + 2;
    try testing.expectEqualStrings("K", s.at(bx, frame.y + 3).glyph()); // "Keep…"
    // a corner glyph got drawn (border present)
    try testing.expect(s.at(frame.x, frame.y).len > 0);
}

test "cell renderer: clamps to a narrow surface without overflowing bounds" {
    var s = try Surface.init(testing.allocator, 10, 9);
    defer s.deinit(testing.allocator);
    const req = Request{ .title = "A very long title that exceeds the surface", .text = "body", .buttons = .ok };
    const frame = renderModal(&s, req, 0);
    try testing.expect(frame.x + frame.w <= s.w); // never wider than the surface
}

// ── button-focus state machine tests ─────────────────────────────────────────────────────────────

test "moveFocus: wraps forward and backward through a button set" {
    // yes_no_cancel has 3 buttons (indices 0, 1, 2)
    try testing.expectEqual(@as(usize, 1), moveFocus(.yes_no_cancel, 0, 1)); // 0 → 1
    try testing.expectEqual(@as(usize, 2), moveFocus(.yes_no_cancel, 1, 1)); // 1 → 2
    try testing.expectEqual(@as(usize, 0), moveFocus(.yes_no_cancel, 2, 1)); // 2 → 0 (wrap)
    try testing.expectEqual(@as(usize, 2), moveFocus(.yes_no_cancel, 0, -1)); // 0 → 2 (wrap back)
    try testing.expectEqual(@as(usize, 0), moveFocus(.yes_no_cancel, 1, -1)); // 1 → 0
}

test "moveFocus: single-button set stays at 0 regardless of delta" {
    try testing.expectEqual(@as(usize, 0), moveFocus(.ok, 0, 1));
    try testing.expectEqual(@as(usize, 0), moveFocus(.ok, 0, -1));
}

test "classifyKey: Enter and Space confirm; Esc cancels" {
    try testing.expectEqual(ModalAction.confirm, classifyKey(Keystroke.key(.enter)));
    try testing.expectEqual(ModalAction.confirm, classifyKey(Keystroke.char(' ')));
    try testing.expectEqual(ModalAction.cancel, classifyKey(Keystroke.key(.escape)));
}

test "classifyKey reads chords" {
    // Private Use text is text, not a Right arrow.
    try testing.expectEqual(ModalAction.ignore, classifyKey(Keystroke.char(0xF005)));
    switch (classifyKey(Keystroke.with(.tab, .{ .shift = true }))) {
        .move => |d| try testing.expectEqual(@as(isize, -1), d),
        else => return error.WrongVariant,
    }
    try testing.expectEqual(ModalAction.confirm, classifyKey(Keystroke.char(' ')));
    try testing.expectEqual(ModalAction.confirm, classifyKey(Keystroke.key(.enter)));
}

test "classifyKey: Tab moves +1, Shift-Tab moves -1" {
    switch (classifyKey(Keystroke.key(.tab))) {
        .move => |d| try testing.expectEqual(@as(isize, 1), d),
        else => return error.WrongVariant,
    }
    switch (classifyKey(Keystroke.with(.tab, .{ .shift = true }))) {
        .move => |d| try testing.expectEqual(@as(isize, -1), d),
        else => return error.WrongVariant,
    }
}

test "classifyKey: arrow virtual keys move focus (Left/Up back, Right/Down forward)" {
    switch (classifyKey(Keystroke.key(.arrow_right))) { // Right
        .move => |d| try testing.expectEqual(@as(isize, 1), d),
        else => return error.WrongVariant,
    }
    switch (classifyKey(Keystroke.key(.arrow_left))) { // Left
        .move => |d| try testing.expectEqual(@as(isize, -1), d),
        else => return error.WrongVariant,
    }
    switch (classifyKey(Keystroke.key(.arrow_down))) { // Down
        .move => |d| try testing.expectEqual(@as(isize, 1), d),
        else => return error.WrongVariant,
    }
    switch (classifyKey(Keystroke.key(.arrow_up))) { // Up
        .move => |d| try testing.expectEqual(@as(isize, -1), d),
        else => return error.WrongVariant,
    }
}

test "classifyKey: alphanumeric keys and other codes ⇒ ignore" {
    try testing.expectEqual(ModalAction.ignore, classifyKey(Keystroke.char('a')));
    try testing.expectEqual(ModalAction.ignore, classifyKey(Keystroke.char('Q')));
    try testing.expectEqual(ModalAction.ignore, classifyKey(Keystroke.char('m')));
    try testing.expectEqual(ModalAction.ignore, classifyKey(Keystroke.with(.space, .{ .ctrl = true })));
}

test "state machine round-trip: navigate yes_no_cancel by key sequence, confirm" {
    // Simulate: start at 0 (Yes), Tab → No, Tab → Cancel, Shift-Tab → No, Enter → No
    const buttons: Buttons = .yes_no_cancel;
    var focus: usize = 0; // start on Yes

    const tab = classifyKey(Keystroke.key(.tab));
    switch (tab) {
        .move => |d| focus = moveFocus(buttons, focus, d),
        else => {},
    }
    try testing.expectEqual(@as(usize, 1), focus); // now on No

    const tab2 = classifyKey(Keystroke.key(.tab));
    switch (tab2) {
        .move => |d| focus = moveFocus(buttons, focus, d),
        else => {},
    }
    try testing.expectEqual(@as(usize, 2), focus); // now on Cancel

    const shift_tab = classifyKey(Keystroke.with(.tab, .{ .shift = true }));
    switch (shift_tab) {
        .move => |d| focus = moveFocus(buttons, focus, d),
        else => {},
    }
    try testing.expectEqual(@as(usize, 1), focus); // back on No

    const enter = classifyKey(Keystroke.key(.enter));
    switch (enter) {
        .confirm => try testing.expectEqual(Result.no, resultAt(buttons, focus)),
        else => return error.WrongVariant,
    }
}

// ── ModalState (cell-backend non-terminal modal) tests ───────────────────────────────────────────

test "ModalState: starts on the first button; Enter returns its result" {
    var ms = ModalState.init(.{ .title = "Q", .text = "?", .buttons = .yes_no });
    try testing.expectEqual(@as(usize, 0), ms.focused);
    try testing.expect(!ms.isDone());
    // Enter on the focused (first) button → Yes
    const r = ms.step(Keystroke.key(.enter));
    try testing.expectEqual(Result.yes, r.?);
    try testing.expect(ms.isDone());
}

test "ModalState: Tab moves focus; Enter returns the newly focused button" {
    var ms = ModalState.init(.{ .title = "Q", .text = "?", .buttons = .yes_no_cancel });
    // Tab → focus 1 (No)
    try testing.expect(ms.step(Keystroke.key(.tab)) == null);
    try testing.expectEqual(@as(usize, 1), ms.focused);
    // Tab again → focus 2 (Cancel)
    try testing.expect(ms.step(Keystroke.key(.tab)) == null);
    try testing.expectEqual(@as(usize, 2), ms.focused);
    // Enter → Cancel
    const r = ms.step(Keystroke.key(.enter));
    try testing.expectEqual(Result.cancel, r.?);
}

test "ModalState: Esc returns .closed" {
    var ms = ModalState.init(.{ .title = "Q", .text = "?", .buttons = .ok_cancel });
    const r = ms.step(Keystroke.key(.escape)); // Esc
    try testing.expectEqual(Result.closed, r.?);
    try testing.expect(ms.isDone());
}

test "ModalState: after done, further step calls return .closed (idempotent)" {
    var ms = ModalState.init(.{ .title = "Q", .text = "?", .buttons = .ok });
    _ = ms.step(Keystroke.key(.enter)); // confirm → done
    try testing.expect(ms.isDone());
    // calling step again returns .closed without changing state
    const r2 = ms.step(Keystroke.key(.enter));
    try testing.expectEqual(Result.closed, r2.?);
}

test "ModalState: Space confirms; arrow keys move focus (virtual keys)" {
    var ms = ModalState.init(.{ .title = "Q", .text = "?", .buttons = .ok_cancel });
    // Right arrow chord → move +1 → Cancel (index 1)
    try testing.expect(ms.step(Keystroke.key(.arrow_right)) == null);
    try testing.expectEqual(@as(usize, 1), ms.focused);
    // Space confirms
    const r = ms.step(Keystroke.char(' '));
    try testing.expectEqual(Result.cancel, r.?);
}

test "ModalState: render draws the modal onto a surface without crashing" {
    var s = try Surface.init(testing.allocator, 40, 12);
    defer s.deinit(testing.allocator);
    const ms = ModalState.init(.{ .title = "Delete?", .text = "This cannot be undone.", .buttons = .yes_no, .icon = .warning });
    const frame = ms.render(&s);
    // frame is within the surface bounds
    try testing.expect(frame.w >= 2 and frame.h == 7);
    try testing.expect(frame.x + frame.w <= s.w);
    try testing.expect(frame.y + frame.h <= s.h);
    // The body text appears at the interior x (frame.x + 2), body row (frame.y + 3)
    const bx = frame.x + 2;
    try testing.expectEqualStrings("T", s.at(bx, frame.y + 3).glyph()); // "This…"
}

test "ModalState: focus wraps around (Tab past the last button → first)" {
    var ms = ModalState.init(.{ .title = "Q", .text = "?", .buttons = .yes_no });
    // yes_no has 2 buttons. Tab from 0 → 1 → 0 (wrap)
    _ = ms.step(Keystroke.key(.tab)); // → 1
    try testing.expectEqual(@as(usize, 1), ms.focused);
    _ = ms.step(Keystroke.key(.tab)); // → 0 (wrap)
    try testing.expectEqual(@as(usize, 0), ms.focused);
}

// ── ModalState + OverlayLayer host-loop integration ───────────────────────────────────────────────
//
// The host-loop pattern for a cell-backend modal: the `OverlayLayer` holds normal floating controls
// (tooltips, context menus); the `ModalState` renders OVER the fully-composited surface each frame
// (it is a surface painter, not an overlay *entry* — it blocks the entire scene).
//
//   frame loop:
//     main_root.render(&s)
//     layer.render(&s, ctx)           // non-modal overlays (tooltips, menus)
//     if (modal) _ = modal.render(&s) // modal paints last → wins every cell it covers
//   key handler:
//     if (modal) { if (modal.step(k)) |r| { modal = null; handle(r); } return; }
//     else { /* route to tree */ }
//
// These tests exercise the overlay-host glue: modal renders over main tree + overlays, keypresses
// step it, result is produced, host clears and the normal rendering resumes.

const controls_barrel = @import("controls.zig");
const TextBlock = controls_barrel.TextBlock;
const OverlayLayer = @import("../render/overlay.zig").OverlayLayer;

test "ModalState + OverlayLayer: modal renders OVER the main tree and overlay stack each frame" {
    const saved = core.glyphs.mode;
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = saved;

    // Main tree: a label in the top-left corner.
    var main = TextBlock.init("BACKGROUND");
    _ = main.control.measure(.{ .w = 40, .h = 12 }, core.layout.cell);
    main.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 12 });

    // A non-modal overlay entry already in the layer (tooltip-like).
    var tip = TextBlock.init("tip");
    var layer = OverlayLayer{};
    _ = try layer.push(&tip.control, .{ .x = 35, .y = 0, .w = 3, .h = 1 }, null);

    var s = try Surface.init(testing.allocator, 40, 12);
    defer s.deinit(testing.allocator);

    // ── frame 1: modal not yet open — main tree and overlay visible ────────────────────
    main.control.render(&s);
    layer.render(&s, core.layout.cell);
    try testing.expectEqualStrings("B", s.at(0, 0).glyph()); // "BACKGROUND" at (0,0)
    try testing.expectEqualStrings("t", s.at(35, 0).glyph()); // tooltip overlay painted

    // ── open the modal ───────────────────────────────────────────────────────────────────
    var modal: ?ModalState = ModalState.init(.{
        .title = "Confirm",
        .text = "Save changes?",
        .buttons = .yes_no,
        .icon = .warning,
    });

    // ── frame 2: modal open — renders OVER everything ──────────────────────────────────
    var s2 = try Surface.init(testing.allocator, 40, 12);
    defer s2.deinit(testing.allocator);
    main.control.render(&s2);
    layer.render(&s2, core.layout.cell);
    const frame = modal.?.render(&s2); // modal paints last → wins every cell it covers

    // Modal box is centered and in bounds.
    try testing.expect(frame.w >= 2 and frame.h == 7);
    try testing.expect(frame.x + frame.w <= s2.w);
    try testing.expect(frame.y + frame.h <= s2.h);
    // Border corner was painted by the modal (over whatever was underneath).
    try testing.expectEqualStrings("+", s2.at(frame.x, frame.y).glyph());
    // Body text "Save changes?" appears inside the modal.
    try testing.expectEqualStrings("S", s2.at(frame.x + 2, frame.y + 3).glyph());

    // ── key routing: keys go to the modal while it is open ─────────────────────────────
    // Initial focus = 0 (Yes). Tab → focus 1 (No).
    try testing.expectEqual(@as(?Result, null), modal.?.step(Keystroke.key(.tab))); // still open
    try testing.expect(!modal.?.isDone());
    try testing.expectEqual(@as(usize, 1), modal.?.focused);

    // Enter on "No".
    const r = modal.?.step(Keystroke.key(.enter));
    try testing.expectEqual(Result.no, r.?);
    try testing.expect(modal.?.isDone());

    // Host dismisses: stop passing keys + rendering the modal.
    modal = null;

    // ── frame 3: after dismissal — main tree and overlay resume ────────────────────────
    var s3 = try Surface.init(testing.allocator, 40, 12);
    defer s3.deinit(testing.allocator);
    main.control.render(&s3);
    layer.render(&s3, core.layout.cell);
    // Main tree back at (0,0).
    try testing.expectEqualStrings("B", s3.at(0, 0).glyph());
    // The non-modal tooltip overlay is still in the layer.
    try testing.expectEqualStrings("t", s3.at(35, 0).glyph());
}

test "ModalState host-loop: Esc closes modal as .closed; non-binding keys are swallowed" {
    var modal = ModalState.init(.{ .title = "T", .text = "?", .buttons = .ok_cancel });
    // Non-binding key is ignored while open (stays open, no result).
    try testing.expectEqual(@as(?Result, null), modal.step(Keystroke.char('z')));
    try testing.expect(!modal.isDone());
    // Esc → .closed (abandoned, not the Cancel button).
    const r = modal.step(Keystroke.key(.escape));
    try testing.expectEqual(Result.closed, r.?);
    try testing.expect(modal.isDone());
}

test "ModalState host-loop: single-button ok — Space confirms on first press" {
    var modal = ModalState.init(.{ .title = "Info", .text = "Done.", .buttons = .ok });
    const r = modal.step(Keystroke.char(' '));
    try testing.expectEqual(Result.ok, r.?);
    try testing.expect(modal.isDone());
}

test "ModalState host-loop: post-done step returns .closed (idempotent host guard)" {
    var modal = ModalState.init(.{ .title = "X", .text = "?", .buttons = .ok });
    _ = modal.step(Keystroke.key(.enter)); // done
    // Extra step calls after done return .closed — safe if the host loops an extra time.
    try testing.expectEqual(Result.closed, modal.step(Keystroke.char('x')).?);
    try testing.expectEqual(Result.closed, modal.step(Keystroke.key(.enter)).?);
}

test "renderModal: a surface too small for a frame draws nothing and does not underflow (01M970B92)" {
    for ([_]u16{ 0, 1, 3 }) |w| {
        var s = try Surface.init(testing.allocator, w, 9);
        defer s.deinit(testing.allocator);
        const frame = renderModal(&s, .{ .title = "T", .text = "body", .buttons = .ok }, 0);
        try testing.expect(frame.w < 4);
        try testing.expect(frame.x + frame.w <= w);
    }
}

test "renderModal: the title's width is its display width, not its byte count (01M970B92)" {
    // "\u{4e2d}\u{6587}" is 6 bytes but 4 columns: the frame is sized from columns.
    var s = try Surface.init(testing.allocator, 40, 9);
    defer s.deinit(testing.allocator);
    const frame = renderModal(&s, .{ .title = "\u{4e2d}\u{6587}", .text = "", .buttons = .ok }, 0);
    // inner = max(title 4, body 0, "[OK]" button row) -> the button row (4 or so); a byte count (6) would exceed it.
    const results = buttonResults(.ok);
    const btn_w: u16 = @intCast(buttonLabel(results[0]).len + 2);
    try testing.expectEqual(@max(@as(u16, 4), btn_w) + 4, frame.w);
}
