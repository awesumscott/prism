//! `Console` — a scrollback terminal-pane control.
//!
//! **Buffer model**: a fixed-capacity RING of output text lines — no allocator, all inline storage.
//! Use `ConsoleTyped(max_lines, line_cap, input_cap)` for custom capacities; `Console` is the default
//! (64 output lines × 256 bytes each, 256-byte input line).
//!
//! **Scrollback ring**: a `LineRing`. `appendLine(text)` writes a whole line and advances the head.
//! `append(text)` appends to the current partial line and wraps to a new slot when `line_cap` would be
//! exceeded; `flush()` commits a partial line (a no-op when there is none). The ring overwrites the
//! oldest entry when full, keeping a rolling `max_lines` window.
//!
//! **Input line**: an editable bottom row — printable Unicode inserts at caret; Backspace deletes
//! one scalar left; Enter copies the content, clears the input, then calls `on_submit` with the copy (so keys typed during the callback land in the already-empty input);
//! Left/Right move the caret; Home/End jump to bounds.
//!
//! **Scroll**: Up/Down arrow, PageUp/PageDown and the wheel scroll the scrollback viewport.  At the
//! bottom (`scroll_up == 0`) the view follows new output; scrolled up, it is anchored: each committed
//! line raises `scroll_up` so the same lines stay on screen (until the top one is evicted).
//!
//! **Render**: scrollback lines above, then the input row (prompt + text + caret when focused).
//!
//! **Semantic face**: `role = .region`, focusable; no native widget (`widget = null`).

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const unicode = @import("../text/unicode.zig");
const edit = @import("../text/edit.zig");
const text_row = @import("text_row.zig");
const LineRing = @import("line_ring.zig").LineRing;
const scroll_cursor = @import("scroll_cursor.zig");
const pointer = @import("../input/pointer.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;

/// How many trailing bytes of `s` form an INCOMPLETE UTF-8 sequence (a lead byte still waiting for
/// continuation bytes): 0 when `s` ends on a code-point boundary. Only the last ≤3 bytes can be one.
fn incompleteUtf8Tail(s: []const u8) usize {
    var back: usize = 0;
    while (back < 3 and back < s.len) : (back += 1) {
        const b = s[s.len - 1 - back];
        if ((b & 0xC0) == 0x80) continue; // a continuation byte: keep looking for its lead
        const need: usize = if (b & 0xE0 == 0xC0) 2 else if (b & 0xF0 == 0xE0) 3 else if (b & 0xF8 == 0xF0) 4 else 1;
        const have = back + 1;
        return if (have < need) have else 0;
    }
    return 0; // only continuation bytes in reach (not our partial sequence to carry) or empty
}

/// A scrollback console pane with a fixed inline ring buffer.
/// `max_lines` = scrollback ring capacity; `line_cap` = max bytes per output line;
/// `input_cap`  = max bytes in the input field.
pub fn ConsoleTyped(
    comptime max_lines: usize,
    comptime line_cap: usize,
    comptime input_cap: usize,
) type {
    comptime std.debug.assert(max_lines >= 1);
    comptime std.debug.assert(line_cap >= 1);
    comptime std.debug.assert(input_cap >= 1);

    return struct {
        const Self = @This();

        control: Control,

        // ── scrollback ring ──────────────────────────────────────────────────────────────────────────

        ring: LineRing(max_lines, line_cap) = .{},
        /// True when the head slot has uncommitted bytes (partial line in progress via `append`).
        partial: bool = false,

        // ── input line ───────────────────────────────────────────────────────────────────────────────

        input: [input_cap]u8 = undefined,
        /// The input row's length and caret (a scalar boundary), over `input`, edited through `text/edit.zig`.
        ed: edit.State = .{},
        /// Prompt shown before the input text; caller-assigned, read-only.
        prompt: []const u8 = "> ",
        /// Called on Enter with the submitted line. The input is already cleared when this runs; the line is a copy valid until the
        /// callback returns, so typing (or `setInput`) inside the callback cannot alias or wipe it.
        on_submit: ?*const fn (*Control, line: []const u8, ctx: ?*anyopaque) void = null,

        // ── scroll state ─────────────────────────────────────────────────────────────────────────────

        /// Lines scrolled UP from the bottom (0 = follow the bottom); anchored while above 0.
        scroll_up: usize = 0,
        /// The wheel's remainder, in 120ths of a line.
        wheel_acc: pointer.WheelAccum = .{},

        // ── appearance ───────────────────────────────────────────────────────────────────────────────

        /// The IME composition in progress (`VTable.text_preedit`): drawn on the input row at the caret, never in the input.
        preedit: edit.Preedit = .{},

        prompt_fg: ?Color = null, // prompt string; null → theme `.accent`

        const vtable = Control.VTable{
            .measure = measureFn,
            .arrange = core.noopArrange,
            .render = renderFn,
            .children = core.noopChildren,
            .paint = paintFn,
            .text_caret = caretFn,
            .text_preedit = preeditFn,
            // widget = null — cell-composite only
            .native = .owner_draw,
            .semanticText = semanticTextFn,
            .semanticCaret = semanticCaretFn,
            .semanticScroll = semanticScrollFn,
        };

        /// `VTable.semanticScroll`: the scrollback line holding `offset` at the top (or the bottom) of the rows shown.
        fn semanticScrollFn(c: *Control, offset: usize, align_top: bool) void {
            const self: *Self = @fieldParentPtr("control", c);
            self.scrollIntoView(offset, align_top, c.rect.h);
        }

        /// Scroll the scrollback so the line holding byte `offset` of `writeScrollback`'s text is the first of the `rows_high - 1` scrollback rows
        /// shown (`align_top`) or the last. An offset past the committed lines (the partial line, a Repl's input row) is the bottom.
        pub fn scrollIntoView(self: *Self, offset: usize, align_top: bool, rows_high: u16) void {
            const count = self.lineCount();
            if (count == 0) return;
            const shown: usize = @max(1, @as(usize, rows_high) -| 1);
            var line: usize = count;
            var end: usize = 0;
            for (0..count) |i| {
                end += self.ring.get(i).?.len + 1;
                if (offset < end) {
                    line = i;
                    break;
                }
            }
            const view_end: usize = if (line >= count) count else if (align_top) @min(count, line + shown) else line + 1;
            self.scroll_up = count - view_end;
            self.control.invalidate(.visual);
        }

        /// The scrollback's end is the caret (the input row follows the last line), and the view starts at the first scrollback row shown
        /// (the cell path's window: `r.h - 1` rows ending `scroll_up` lines above the newest).
        fn semanticCaretFn(c: *const Control) core.SemanticCaret {
            const self: *const Self = @fieldParentPtr("control", c);
            return self.scrollbackCaret(c.rect.h);
        }

        pub fn scrollbackCaret(self: *const Self, rows_high: u16) core.SemanticCaret {
            const count = self.lineCount();
            const view_end: usize = if (self.scroll_up >= count) 0 else count - self.scroll_up;
            const view_start: usize = view_end -| (@as(usize, rows_high) -| 1);
            var bytes: usize = 0;
            var end: usize = 0;
            for (0..count) |i| {
                const l = self.ring.get(i).?;
                if (i == view_start) bytes = end;
                end += l.len + 1;
            }
            if (view_start >= count) bytes = end;
            if (self.partial) end += self.ring.head().len;
            // the committed lines drawn from the top: `renderFn` and `paintFn` draw no more, the partial line never
            return .{ .caret = end, .anchor = end, .view = bytes, .view_rows = view_end - @min(view_start, view_end) };
        }

        /// A Repl's document: the scrollback, then (a row of its own after an open partial line) the input row, the prompt and the typed
        /// input, so a reader follows what is typed. Its caret and anchor are the input's, the scrollback lines drawn are `view_rows` and
        /// the input row is the `tail_row` (the bottom row), wherever the scrollback is scrolled to.
        pub fn writeDocument(self: *const Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            try self.writeScrollback(w);
            if (self.partial) try w.writeByte('\n');
            try w.writeAll(self.prompt);
            try w.writeAll(self.inputSlice());
        }

        pub fn documentCaret(self: *const Self, rows_high: u16) core.SemanticCaret {
            var sc = self.scrollbackCaret(rows_high);
            const input_at = sc.caret + @intFromBool(self.partial) + self.prompt.len;
            sc.caret = input_at + self.ed.caret;
            sc.anchor = input_at + (self.ed.anchor orelse self.ed.caret);
            sc.tail_row = @as(usize, rows_high) -| 1; // the input row is always the bottom row, whatever the scrollback shows above it
            sc.live = true; // the input cursor moves as it is typed in
            return sc;
        }

        /// The scrollback, oldest line first, one per line, then the partial line in progress: what a screen reader (UI Automation's
        /// Value) reads. The input row is the user's own typing and is not in it.
        fn semanticTextFn(c: *const Control, w: *std.Io.Writer) std.Io.Writer.Error!void {
            const self: *const Self = @fieldParentPtr("control", c);
            return self.writeScrollback(w);
        }

        pub fn writeScrollback(self: *const Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            for (0..self.ring.count()) |i| {
                try w.writeAll(self.ring.get(i).?);
                try w.writeByte('\n');
            }
            if (self.partial) try w.writeAll(self.ring.head());
        }

        // ── init ─────────────────────────────────────────────────────────────────────────────────────

        pub fn init() Self {
            return .{
                .control = .{
                    .vtable = &vtable,
                    .role = .region,
                    .on_keystroke = onKeystroke,
                    .on_wheel = onWheel,
                },
            };
        }

        // ── public scrollback API ────────────────────────────────────────────────────────────────────

        /// Append `text` to the current partial line, wrapping to a new slot when full.
        pub fn append(self: *Self, text: []const u8) void {
            var remaining = text;
            while (remaining.len > 0) {
                // Starting fresh on the head slot (not mid-partial): clear it. This is the moment the
                // evicted entry goes: only when we are about to write.
                if (!self.partial) self.ring.clearHead();
                const avail = line_cap -| self.ring.headLen();
                if (avail == 0) {
                    self.wrapCarryingTail();
                    continue;
                }
                const raw_chunk = @min(remaining.len, avail);
                var chunk = raw_chunk;
                if (chunk < remaining.len) {
                    // Wrapping (not writing all of `remaining` this pass): back `chunk` off to the
                    // last complete UTF-8 code-point boundary <= avail, so a wrap never splits a code
                    // point across two scrollback lines -- the Zig twin of the C# `Eval` guard
                    // (Trampolines.cs, 01M28K4R6). `text` is UTF-8 by contract and `remaining` is
                    // always a suffix starting on a boundary (01M28PCSY finding 2).
                    chunk = unicode.floorScalar(remaining, chunk);
                }
                if (chunk == 0) {
                    if (self.ring.headLen() == 0) {
                        // A FRESH, maximally-available slot still can't fit one whole code point
                        // (`line_cap` narrower than a UTF-8 scalar -- a degenerate `ConsoleTyped`
                        // config, never `Console`'s default 256). There is no boundary left to retreat
                        // to without spinning forever between "back off to 0" and "flush and retry
                        // into an equally-too-small fresh slot" -- accept the split (the pre-fix
                        // behavior) so `append` always makes forward progress.
                        chunk = raw_chunk;
                    } else {
                        // A PARTIALLY-filled slot: flush what's committed and retry into a fresh slot
                        // (a full `line_cap` of room), rather than write nothing forever.
                        self.wrapCarryingTail();
                        continue;
                    }
                }
                self.ring.headWrite(remaining[0..chunk]);
                self.partial = true;
                remaining = remaining[chunk..];
            }
            self.control.invalidate(.visual);
        }

        /// Wrap the partial line in `slot` onto a fresh line, carrying any INCOMPLETE UTF-8 sequence at
        /// its tail along with it. The back-off above keeps one call's `text` from splitting a code point,
        /// but a caller streaming output in pieces (`prism_console_append`/`prism_repl_append` from a
        /// socket read) can end one call mid-code-point and start the next on its continuation bytes —
        /// the lead bytes must follow them to the new line, or the code point is split across two lines
        /// (01M28T85G nit). A tail that is the WHOLE line (a degenerate `line_cap`) stays put.
        fn wrapCarryingTail(self: *Self) void {
            const line = self.ring.head();
            const carry = incompleteUtf8Tail(line);
            if (carry == 0 or carry == line.len) {
                self.commit();
                return;
            }
            var held: [3]u8 = undefined;
            @memcpy(held[0..carry], line[line.len - carry ..]);
            self.ring.headTrim(carry);
            self.commit();
            self.ring.clearHead();
            self.ring.headWrite(held[0..carry]);
            self.partial = true;
        }

        /// Write `text` as a complete, standalone line.
        /// If a partial line is in progress it is committed first; after writing `text` the new
        /// line is committed immediately (an empty `text` is an empty line) so the next call starts fresh.
        pub fn appendLine(self: *Self, text: []const u8) void {
            self.flush();
            self.append(text);
            self.endEchoLine();
        }

        /// Commit the partial line, if there is one; a no-op otherwise (the `prism_console_flush`
        /// contract: it never adds a phantom line).
        pub fn flush(self: *Self) void {
            if (self.partial) self.commit();
        }

        /// End a line built with `append`: commit it, and when nothing was appended (an empty line) commit
        /// an empty one. Repl's echo of an empty prompt and an empty command.
        pub fn endEchoLine(self: *Self) void {
            if (self.partial) {
                self.commit();
            } else {
                self.ring.push("");
                self.noteCommitted();
            }
        }

        /// Number of live (committed) lines in the ring (≤ max_lines).
        pub fn lineCount(self: *const Self) usize {
            return self.ring.count();
        }

        /// Committed line `i`, oldest = 0; null when out of range.
        pub fn lineSlice(self: *const Self, i: usize) ?[]const u8 {
            return self.ring.get(i);
        }

        /// Scroll up by `n` lines (clamped to the oldest line).
        pub fn scrollUp(self: *Self, n: usize) void {
            const count = self.lineCount();
            const max_up = if (count > 0) count - 1 else 0;
            self.scroll_up = @min(self.scroll_up +| n, max_up);
            self.control.invalidate(.visual);
        }

        /// Scroll down by `n` lines; the bottom (0) follows new output again.
        pub fn scrollDown(self: *Self, n: usize) void {
            self.scroll_up -|= n;
            self.control.invalidate(.visual);
        }

        /// The wheel moves the scrollback through `scroll_cursor.wheelRows` over the index of the top
        /// anchored line (`count - 1 - scroll_up`); a page is the rows less two. False at either end, so the
        /// wheel passes outward.
        fn onWheel(c: *Control, ev: pointer.WheelEvent) bool {
            const self: *Self = @fieldParentPtr("control", c);
            const px: i32 = if (c.last_ctx) |lc| (if (lc.pixel != null) @max(lc.line_height, 1) else 1) else 1;
            const rows: usize = if (c.last_ctx) |lc| @max(c.rect.h / @max(lc.line_height, 1), 3) else 3;
            const count = self.lineCount();
            if (count == 0) return false;
            var top: usize = count - 1 - self.scroll_up;
            if (!scroll_cursor.wheelRows(&top, &self.wheel_acc, ev, count, 1, rows - 2, px)) return false;
            self.scroll_up = count - 1 - top;
            self.control.invalidate(.visual);
            return true;
        }

        /// Current input buffer as a const slice.
        pub fn inputSlice(self: *const Self) []const u8 {
            return edit.text(&self.input, self.ed);
        }

        // ── ring internals ───────────────────────────────────────────────────────────────────────────

        /// Commit the head line. The next head slot is cleared lazily in `append`, so a live entry is not
        /// clobbered before it is evicted.
        fn commit(self: *Self) void {
            self.ring.commit();
            self.partial = false;
            self.noteCommitted();
        }

        /// A line was committed: a scrolled-up view keeps its lines (`scroll_up` rises with the ring, to the
        /// oldest line); at the bottom it follows.
        fn noteCommitted(self: *Self) void {
            if (self.scroll_up > 0) self.scroll_up = @min(self.scroll_up + 1, self.lineCount() - 1);
        }

        // ── input helpers ────────────────────────────────────────────────────────────────────────────

        /// Replace the whole input row with `text` (cut to `input_cap` at a scalar boundary), the caret at the end.
        /// What Repl's history recall and completion write.
        pub fn setInput(self: *Self, text: []const u8) void {
            self.dropPreedit();
            _ = edit.load(&self.input, &self.ed, text);
            self.control.invalidate(.visual);
        }

        /// Append as much of `text` as fits whole scalars at the end of the input, the caret after it.
        pub fn appendInput(self: *Self, text: []const u8) void {
            self.dropPreedit();
            const fit = unicode.cutScalar(text, input_cap - self.ed.len);
            _ = edit.moveTo(&self.ed, self.ed.len, false);
            _ = edit.insert(&self.input, &self.ed, fit);
            self.control.invalidate(.visual);
        }

        /// `VTable.text_preedit`: a non-empty composition over a selection first deletes the selection.
        fn preeditFn(c: *Control, txt: []const u8, cursor: ?core.PreeditCursor) void {
            const self: *Self = @fieldParentPtr("control", c);
            if (txt.len > 0 and edit.selection(self.ed) != null) _ = edit.deleteLeft(&self.input, &self.ed);
            self.preedit.set(txt, cursor);
            self.control.invalidate(.visual);
        }

        /// End an active composition (a key, `setInput` or `appendInput` replaces what it was anchored to).
        pub fn dropPreedit(self: *Self) void {
            if (!self.preedit.active()) return;
            self.preedit.clear();
            self.control.invalidate(.visual);
        }

        fn deco(self: *const Self) text_row.Deco {
            return .{
                .caret = self.ed.caret,
                .preedit = self.preedit.slice(),
                .pre_cur = if (self.preedit.active()) self.preedit.cur else null,
            };
        }

        fn inputInsert(self: *Self, encoded: []const u8) void {
            if (edit.insert(&self.input, &self.ed, encoded) == .changed) self.control.invalidate(.visual);
        }

        fn inputDeleteLeft(self: *Self) void {
            if (edit.deleteLeft(&self.input, &self.ed) == .changed) self.control.invalidate(.visual);
        }

        fn inputMove(self: *Self, pos: usize) void {
            if (edit.moveTo(&self.ed, pos, false)) self.control.invalidate(.visual);
        }

        fn inputSubmit(self: *Self) void {
            // Copy, clear, then call: the callback may run long and re-enter with keys (or set the input itself).
            var line: [input_cap]u8 = undefined;
            const n = self.ed.len;
            @memcpy(line[0..n], self.inputSlice());
            _ = edit.load(&self.input, &self.ed, "");
            self.control.invalidate(.visual);
            if (self.on_submit) |h| h(&self.control, line[0..n], self.control.ctx);
        }

        // ── vtable ───────────────────────────────────────────────────────────────────────────────────

        fn onKeystroke(c: *Control, ks: Keystroke) bool {
            const self: *Self = @fieldParentPtr("control", c);
            self.dropPreedit();
            return switch (ks) {
                .text => |cp| blk: {
                    if (!core.isTextScalar(cp)) break :blk false;
                    var enc: [4]u8 = undefined;
                    const bytes = edit.encode(cp, &enc);
                    if (bytes.len == 0) break :blk false;
                    self.inputInsert(bytes);
                    break :blk true;
                },
                .chord => |ch| switch (ch.key) {
                    .arrow_up => blk: {
                        self.scrollUp(1);
                        break :blk true;
                    },
                    .arrow_down => blk: {
                        self.scrollDown(1);
                        break :blk true;
                    },
                    .page_up => blk: {
                        self.scrollUp(10);
                        break :blk true;
                    },
                    .page_down => blk: {
                        self.scrollDown(10);
                        break :blk true;
                    },
                    .backspace => blk: {
                        self.inputDeleteLeft();
                        break :blk true;
                    },
                    .enter => blk: {
                        self.inputSubmit();
                        break :blk true;
                    },
                    .arrow_left => blk: {
                        self.inputMove(edit.left(&self.input, self.ed));
                        break :blk true;
                    },
                    .arrow_right => blk: {
                        self.inputMove(edit.right(&self.input, self.ed));
                        break :blk true;
                    },
                    .home => blk: {
                        self.inputMove(0);
                        break :blk true;
                    },
                    .end => blk: {
                        self.inputMove(self.ed.len);
                        break :blk true;
                    },
                    .tab, .escape => false, // pass to FocusRing
                    else => false,
                },
            };
        }

        /// The caret's rect in the unit last measured in: on the input row pinned to the bottom band
        /// of the field, after the prompt and the input text before the caret.
        fn caretFn(c: *const Control) Rect {
            const self: *const Self = @fieldParentPtr("control", c);
            const ctx = c.last_ctx orelse return .{};
            const r = c.rect;
            const pad: u16 = if (ctx.pixel) |m| m.fieldInset() else 0;
            const lh: u16 = @max(1, ctx.line_height);
            const inner_h = r.h -| pad -| pad;
            const sb_rows: u16 = (inner_h / lh) -| 1;
            return .{
                .x = r.x +| pad +| ctx.textWidth(self.prompt) +| text_row.caretAdvance(ctx, self.inputSlice(), 0, self.deco()),
                .y = r.y +| pad +| sb_rows *| lh,
                .w = ctx.textWidth("|"),
                .h = ctx.line_height,
            };
        }

        fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
            _ = c;
            _ = ctx;
            if (avail.w == 0 or avail.h == 0) return .{ .w = 0, .h = 0 };
            return avail; // Console takes all available space
        }

        fn renderFn(c: *const Control, s: *Surface) void {
            const self: *const Self = @fieldParentPtr("control", c);
            const r = c.rect;
            if (r.w == 0 or r.h == 0) return;

            const base_col: Color = s.theme.ink(.{});
            const prm_col: Color = self.prompt_fg orelse s.theme.color(.accent);
            const end_x = r.x +| r.w;

            // The input row occupies the bottom-most cell row.
            const input_y = r.y +| (r.h - 1);
            // Scrollback rows: everything above the input row.
            const sb_rows: u16 = r.h - 1;

            // ── scrollback ──────────────────────────────────────────────────────────────────────────
            const count = self.lineCount();
            const view_end: usize = if (self.scroll_up >= count) 0 else count - self.scroll_up;
            const view_start: usize = view_end -| sb_rows;
            const view_count = view_end - view_start;

            var di: usize = 0;
            while (di < view_count) : (di += 1) {
                const y = r.y +| @as(u16, @intCast(di));
                if (y >= input_y) break;
                _ = render.drawText(s, r.x, y, end_x, (self.lineSlice(view_start + di) orelse ""), base_col);
            }

            // ── input row ───────────────────────────────────────────────────────────────────────────
            const x_after_prompt = render.drawText(s, r.x, input_y, end_x, self.prompt, prm_col);
            if (self.preedit.active() and c.focusLit(s.host_focused)) {
                text_row.renderRow(s, x_after_prompt, input_y, end_x, base_col, self.inputSlice(), 0, self.deco());
                return;
            }
            _ = render.drawText(s, x_after_prompt, input_y, end_x, self.inputSlice(), base_col);

            if (c.focusLit(s.host_focused)) {
                // Compute the caret's render column: prompt width + display width of text before caret.
                // `ed.caret` is a byte offset always at a UTF-8 boundary; displayWidth walks
                // grapheme clusters so double-width characters advance the column by 2.
                const cols_before_caret = unicode.displayWidth(self.input[0..self.ed.caret]);
                const caret_x = x_after_prompt +| cols_before_caret;
                if (caret_x < end_x) {
                    _ = render.drawText(s, caret_x, input_y, end_x, "|", s.theme.color(.accent));
                }
            }
        }

        /// Pixel-paint vtable body (rendering Projection 2 — the self-rendered terminal pane). DEFINING
        /// look: a SUNKEN text field (recessed bg fill + `sunkenFrame` bevel), the scrollback rows drawn
        /// top-down at pixel `line_height` pitch, and the input row (prompt + text + `|` caret when
        /// focused) pinned to the bottom band of the inner field — the SAME layout the cell `renderFn`
        /// composes, but at pixel fidelity. Honours the SAME `scroll_up` offset the cell path shows; the
        /// native viewport is `inner_h / line_height` rows (one reserved for the input line, mirroring the
        /// cell path's `sb_rows = r.h - 1`). No captured `nat_*` geometry is needed: Console's scroll
        /// clamps to `lineCount()-1` (viewport-independent, no cursor-follow), so the window math never
        /// runs outside a paint and never needs a painter (unlike List/TableView cursor-follow). No-op
        /// fallback when not engaged (CellAdapter owns the cell projection — the dual-mode invariant).
        fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
            const self: *const Self = @fieldParentPtr("control", c);
            const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
            const painter = pc.painter;
            const m = pc.m;
            const r = pc.r;

            // 1) Recessed field fill + the sunken frame (the terminal-pane border); `inner` is content.
            const inner = painter.sunkenField(r, theme, m, c.style.elevationOr(.recessed));
            const lh = @as(u32, painter.ps.metrics.line_height);
            if (lh == 0 or inner.h < lh) return; // no room for even the input row

            const bg_rgba = painter.fill(theme, .bg);
            const base_col: Color = theme.ink(.{});
            const base_rgba = painter.resolveColor(base_col, false);
            const prm_col: Color = self.prompt_fg orelse theme.color(.accent);
            const prm_rgba = painter.resolveColor(prm_col, false);
            const accent_rgba = painter.ink(theme, .accent);

            const x0 = inner.x;
            const inner_right = inner.x +| inner.w;

            // The input row occupies the BOTTOM row band of the inner field; scrollback fills the rest
            // above (mirrors the cell path: `input_y = r.y + r.h - 1`, `sb_rows = r.h - 1`).
            const total_rows: u32 = inner.h / lh;
            const sb_rows: u32 = total_rows - 1; // total_rows ≥ 1 (guarded above); ≥ 0 scrollback rows
            const input_ty = inner.y +| sb_rows *| lh;

            // ── scrollback (same visible-window math as renderFn, keyed off the shared `scroll_up`) ──
            const count = self.lineCount();
            const view_end: usize = if (self.scroll_up >= count) 0 else count - self.scroll_up;
            const view_start: usize = view_end -| sb_rows;
            const view_count = view_end - view_start;
            var di: usize = 0;
            while (di < view_count) : (di += 1) {
                const ty = inner.y +| @as(u32, @intCast(di)) *| lh;
                if (ty +| lh > input_ty) break; // never overrun into the input row band
                painter.drawText(x0, ty, (self.lineSlice(view_start + di) orelse ""), base_rgba, bg_rgba);
            }

            // ── input row: prompt (accent), then the buffer (fg), then the caret when focused ──
            painter.drawText(x0, input_ty, self.prompt, prm_rgba, bg_rgba);
            const prompt_w = @as(u32, painter.ps.metrics.textWidth(self.prompt));
            const after_prompt_x = x0 +| prompt_w;
            if (self.preedit.active() and c.focusLit(painter.ps.host_focused)) {
                const ink = text_row.Ink{ .text = base_rgba, .bg = bg_rgba, .sel_fg = bg_rgba, .sel_bg = accent_rgba, .caret = accent_rgba };
                text_row.paintRow(painter, after_prompt_x, input_ty, self.inputSlice(), 0, self.deco(), ink);
                return;
            }
            painter.drawText(after_prompt_x, input_ty, self.inputSlice(), base_rgba, bg_rgba);
            if (c.focusLit(painter.ps.host_focused)) {
                // Caret pixel offset = advance of the text before the caret (byte offset at a UTF-8
                // boundary). Uses the font's monospace advance — the native analogue of the cell path's
                // display-column caret; the bitmap font advances one cell_w per codepoint.
                const caret_px = @as(u32, painter.ps.metrics.textWidth(self.input[0..self.ed.caret]));
                const caret_x = after_prompt_x +| caret_px;
                if (caret_x < inner_right) painter.drawText(caret_x, input_ty, "|", accent_rgba, bg_rgba);
            }
        }
    };
}

/// A Console's capacities. The defaults are the default `Console`'s: 64 output lines × 256 bytes each,
/// 256-byte input field.
pub const ConsoleConfig = struct {
    max_lines: usize = 64,
    line_cap: usize = 256,
    input_cap: usize = 256,
};

const default_config: ConsoleConfig = .{};

/// The default Console, sized by `ConsoleConfig`'s defaults.
pub const Console = ConsoleTyped(default_config.max_lines, default_config.line_cap, default_config.input_cap);

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Console: semanticCaret is the end of the scrollback and the view starts at the first scrollback row shown" {
    var c = Console.init();
    c.appendLine("a");
    c.appendLine("bb");
    c.appendLine("c");
    c.appendLine("d");
    c.control.rect = .{ .x = 0, .y = 0, .w = 20, .h = 3 }; // two scrollback rows and the input row
    const sc = c.control.vtable.semanticCaret.?(&c.control);
    try testing.expectEqual(@as(usize, 9), sc.caret); // "a\nbb\nc\nd\n"
    try testing.expectEqual(sc.caret, sc.anchor);
    try testing.expectEqual(@as(usize, 5), sc.view); // the rows "c" and "d" are shown
    c.scrollUp(1); // one line back: "bb" and "c"
    try testing.expectEqual(@as(usize, 2), c.control.vtable.semanticCaret.?(&c.control).view);
    c.append("par"); // the partial line is part of the text the caret ends
    try testing.expectEqual(@as(usize, 12), c.control.vtable.semanticCaret.?(&c.control).caret);
}

test "Console: acceptsText comes with text_caret, on the bottom input row after the prompt and text" {
    var c = Console.init();
    try testing.expect(c.control.acceptsText());
    c.prompt = "> ";
    for ("hi") |ch| _ = c.control.keystroke(Keystroke.char(ch));
    c.control.rect = .{ .x = 2, .y = 1, .w = 20, .h = 6 };
    c.control.last_ctx = core.layout.cell;
    const r = c.control.vtable.text_caret.?(&c.control);
    try testing.expectEqual(@as(u16, 6), r.x); // 2 + "> " + "hi"
    try testing.expectEqual(@as(u16, 6), r.y); // the last of 6 rows from y=1
}

test "Console: typing at input_cap leaves the row unchanged; editing keys pin the migration" {
    var c = ConsoleTyped(4, 8, 4).init();
    const typ = struct {
        fn t(cc: anytype, ch: u21) bool {
            return cc.control.keystroke(Keystroke{ .text = ch });
        }
    }.t;
    for ("abcd") |ch| try testing.expect(typ(&c, ch));
    try testing.expect(typ(&c, 'e')); // consumed, but nothing fits
    try testing.expectEqualStrings("abcd", c.inputSlice());
    try testing.expectEqual(@as(usize, 4), c.ed.caret);
    try testing.expect(c.control.keystroke(Keystroke.key(.arrow_left)));
    try testing.expectEqual(@as(usize, 3), c.ed.caret);
    try testing.expect(c.control.keystroke(Keystroke.key(.home)));
    try testing.expectEqual(@as(usize, 0), c.ed.caret);
    try testing.expect(c.control.keystroke(Keystroke.key(.arrow_right)));
    try testing.expectEqual(@as(usize, 1), c.ed.caret);
    try testing.expect(c.control.keystroke(Keystroke.key(.backspace)));
    try testing.expectEqualStrings("bcd", c.inputSlice());
    try testing.expectEqual(@as(usize, 0), c.ed.caret);
    try testing.expect(c.control.keystroke(Keystroke.key(.end)));
    try testing.expectEqual(@as(usize, 3), c.ed.caret);
    try testing.expect(typ(&c, 'x')); // room for one again, at the caret (the end)
    try testing.expectEqualStrings("bcdx", c.inputSlice());
}

test "Console: init — empty ring, no input, no scroll" {
    const c = Console.init();
    try testing.expectEqual(@as(usize, 0), c.lineCount());
    try testing.expectEqualStrings("", c.inputSlice());
    try testing.expectEqual(@as(usize, 0), c.ed.caret);
    try testing.expectEqual(@as(usize, 0), c.scroll_up);
}

test "Console: appendLine adds committed lines, lineSlice oldest→newest" {
    var c = Console.init();
    c.appendLine("hello");
    c.appendLine("world");
    try testing.expectEqual(@as(usize, 2), c.lineCount());
    try testing.expectEqualStrings("hello", c.lineSlice(0).?);
    try testing.expectEqualStrings("world", c.lineSlice(1).?);
}

test "Console: append accumulates in the partial head line" {
    var c = ConsoleTyped(4, 32, 32).init();
    c.append("foo");
    c.append("bar");
    // Head is partial — committed = 0, lineCount = 0
    try testing.expectEqual(@as(usize, 0), c.lineCount());
    // Commit by calling appendLine which flushes partial first
    c.appendLine("baz");
    // Now: "foobar" committed (slot 0), "baz" committed (slot 1)
    try testing.expectEqual(@as(usize, 2), c.lineCount());
    try testing.expectEqualStrings("foobar", c.lineSlice(0).?);
    try testing.expectEqualStrings("baz", c.lineSlice(1).?);
}

test "Console: append never splits a UTF-8 code point across two scrollback lines" {
    // line_cap=8 is too small to hold "abcdef" (6 bytes) + a full "€" (U+20AC, 3-byte UTF-8:
    // E2 82 AC) — the wrap must land BEFORE the euro sign's lead byte, not mid-sequence.
    var c = ConsoleTyped(4, 8, 8).init();
    c.append("abcdef\u{20AC}");
    c.flush(); // commit the still-partial second slot so both lines are readable
    try testing.expectEqual(@as(usize, 2), c.lineCount());
    try testing.expectEqualStrings("abcdef", c.lineSlice(0).?); // wrap landed on a clean boundary
    try testing.expectEqualStrings("\u{20AC}", c.lineSlice(1).?); // the euro sign arrived WHOLE
}

test "Console: a code point split ACROSS two append calls still lands whole on one line" {
    // A streaming caller (prism_console_append from a socket read) ends one call mid-"€" (E2 82 | AC).
    // The first call's two lead bytes fit the line exactly; the continuation byte in the next call
    // wraps — and the lead bytes must move with it.
    var c = ConsoleTyped(4, 8, 8).init();
    c.append("abcdef\xE2\x82");
    c.append("\xAC!");
    c.flush();
    try testing.expectEqual(@as(usize, 2), c.lineCount());
    try testing.expectEqualStrings("abcdef", c.lineSlice(0).?);
    try testing.expectEqualStrings("\u{20AC}!", c.lineSlice(1).?);
    // With room, a split across calls simply joins on the same line.
    var d = ConsoleTyped(4, 16, 8).init();
    d.append("ab\xE2");
    d.append("\x82\xAC");
    d.flush();
    try testing.expectEqualStrings("ab\u{20AC}", d.lineSlice(0).?);
}

test "Console: append terminates (no hang) when line_cap can't hold even one code point" {
    // A degenerate line_cap (2, narrower than any multibyte UTF-8 scalar): the code point can
    // never be written whole, so `append` must fall back to a raw split rather than spin forever
    // backing off to 0 and re-flushing into an equally-too-small fresh slot.
    var c = ConsoleTyped(4, 2, 8).init();
    c.append("\u{20AC}"); // 3-byte code point into a 2-byte line_cap
    c.flush();
    try testing.expect(c.lineCount() >= 1); // terminated with SOME forward progress, not a hang
}

test "Console: ring wraps — oldest entry overwritten" {
    var c = ConsoleTyped(3, 16, 16).init();
    c.appendLine("A");
    c.appendLine("B");
    c.appendLine("C");
    try testing.expectEqual(@as(usize, 3), c.lineCount());
    c.appendLine("D"); // overwrites A
    try testing.expectEqual(@as(usize, 3), c.lineCount()); // cap stays at 3
    try testing.expectEqualStrings("B", c.lineSlice(0).?); // oldest surviving
    try testing.expectEqualStrings("C", c.lineSlice(1).?);
    try testing.expectEqualStrings("D", c.lineSlice(2).?);
}

test "Console: ring wrap — many lines stabilise at max_lines" {
    var c = ConsoleTyped(4, 8, 8).init();
    for (0..10) |i| {
        var buf: [4]u8 = undefined;
        const sl = std.mem.print(&buf, "L{d}", .{i}) catch unreachable;
        c.appendLine(sl);
    }
    try testing.expectEqual(@as(usize, 4), c.lineCount());
    try testing.expectEqualStrings("L6", c.lineSlice(0).?);
    try testing.expectEqualStrings("L9", c.lineSlice(3).?);
}

test "Console: input submit → callback receives line, input cleared" {
    const Ctx = struct { buf: [32]u8 = undefined, len: usize = 0 };
    var ctx_val = Ctx{};
    const onSubmit = struct {
        fn f(ctrl: *Control, line: []const u8, ctx: ?*anyopaque) void {
            _ = ctrl;
            const p: *Ctx = @ptrCast(@alignCast(ctx.?));
            @memcpy(p.buf[0..line.len], line);
            p.len = line.len;
        }
    }.f;

    var c = Console.init();
    c.control.ctx = &ctx_val;
    c.on_submit = onSubmit;
    _ = c.control.keystroke(Keystroke.char('h'));
    _ = c.control.keystroke(Keystroke.char('i'));
    try testing.expectEqualStrings("hi", c.inputSlice());
    _ = c.control.keystroke(Keystroke.key(.enter));
    try testing.expectEqualStrings("hi", ctx_val.buf[0..ctx_val.len]);
    try testing.expectEqualStrings("", c.inputSlice());
    try testing.expectEqual(@as(usize, 0), c.ed.caret);
}

test "Console: on_submit runs with the input already cleared; keys typed inside the callback survive and never alias the line" {
    const Ctx = struct { buf: [32]u8 = undefined, len: usize = 0, input_was_empty: bool = false };
    var ctx_val = Ctx{};
    const onSubmit = struct {
        fn f(ctrl: *Control, line: []const u8, ctx: ?*anyopaque) void {
            const p: *Ctx = @ptrCast(@alignCast(ctx.?));
            const self: *Console = @fieldParentPtr("control", ctrl);
            p.input_was_empty = self.inputSlice().len == 0;
            _ = ctrl.keystroke(Keystroke.char('d'));
            _ = ctrl.keystroke(Keystroke.char('f'));
            @memcpy(p.buf[0..line.len], line);
            p.len = line.len;
        }
    }.f;

    var c = Console.init();
    c.control.ctx = &ctx_val;
    c.on_submit = onSubmit;
    _ = c.control.keystroke(Keystroke.char('h'));
    _ = c.control.keystroke(Keystroke.char('i'));
    _ = c.control.keystroke(Keystroke.key(.enter));
    try testing.expect(ctx_val.input_was_empty);
    try testing.expectEqualStrings("hi", ctx_val.buf[0..ctx_val.len]);
    try testing.expectEqualStrings("df", c.inputSlice());
    try testing.expectEqual(@as(usize, 2), c.ed.caret);
}

test "Console: Backspace deletes one scalar left in input" {
    var c = Console.init();
    _ = c.control.keystroke(Keystroke.char('A'));
    _ = c.control.keystroke(Keystroke.char('B'));
    _ = c.control.keystroke(Keystroke.key(.backspace));
    try testing.expectEqualStrings("A", c.inputSlice());
    try testing.expectEqual(@as(usize, 1), c.ed.caret);
}

test "Console: input Left/Right/Home/End navigate caret" {
    var c = Console.init();
    _ = c.control.keystroke(Keystroke.char('X'));
    _ = c.control.keystroke(Keystroke.char('Y'));
    _ = c.control.keystroke(Keystroke.key(.arrow_left)); // Left → 1
    try testing.expectEqual(@as(usize, 1), c.ed.caret);
    _ = c.control.keystroke(Keystroke.key(.arrow_right)); // Right → 2
    try testing.expectEqual(@as(usize, 2), c.ed.caret);
    _ = c.control.keystroke(Keystroke.key(.home)); // Home → 0
    try testing.expectEqual(@as(usize, 0), c.ed.caret);
    _ = c.control.keystroke(Keystroke.key(.end)); // End → 2
    try testing.expectEqual(@as(usize, 2), c.ed.caret);
}

test "Console: Tab and Escape not consumed" {
    var c = Console.init();
    try testing.expect(!c.control.keystroke(Keystroke.key(.tab)));
    try testing.expect(!c.control.keystroke(Keystroke.key(.escape)));
}

test "Console: auto-follow — new output stays at bottom" {
    var c = ConsoleTyped(8, 32, 32).init();
    c.appendLine("A");
    c.appendLine("B");
    try testing.expectEqual(@as(usize, 0), c.scroll_up);
}

test "Console: scrolled up, new output keeps the same lines on screen (anchor)" {
    var c = ConsoleTyped(16, 32, 32).init();
    for (0..6) |i| {
        var b: [8]u8 = undefined;
        c.appendLine(std.fmt.bufPrint(&b, "L{d}", .{i}) catch unreachable);
    }
    c.scrollUp(3);
    const top_before = c.lineSlice(c.lineCount() - 1 - c.scroll_up).?;
    try testing.expectEqualStrings("L2", top_before);
    for (0..5) |_| c.appendLine("new");
    try testing.expectEqual(@as(usize, 8), c.scroll_up);
    try testing.expectEqualStrings("L2", c.lineSlice(c.lineCount() - 1 - c.scroll_up).?);
    // Back at the bottom it follows again.
    c.scrollDown(100);
    c.appendLine("x");
    try testing.expectEqual(@as(usize, 0), c.scroll_up);
}

test "Console: the anchor stops at the oldest line when the ring evicts" {
    var c = ConsoleTyped(4, 8, 8).init();
    for (0..4) |_| c.appendLine("a");
    c.scrollUp(2);
    for (0..10) |_| c.appendLine("b");
    try testing.expectEqual(@as(usize, 3), c.scroll_up); // count - 1
}

test "Console: appendLine(\"\") after the ring wraps is an empty line, not the evicted one" {
    var c = ConsoleTyped(3, 8, 8).init();
    c.appendLine("A");
    c.appendLine("B");
    c.appendLine("C");
    c.appendLine("");
    try testing.expectEqual(@as(usize, 3), c.lineCount());
    try testing.expectEqualStrings("B", c.lineSlice(0).?);
    try testing.expectEqualStrings("", c.lineSlice(2).?);
    try testing.expect(c.lineSlice(3) == null);
}

test "Console: get_line(0) is not the partial line while the ring is full" {
    var c = ConsoleTyped(3, 8, 8).init();
    c.appendLine("A");
    c.appendLine("B");
    c.appendLine("C");
    c.append("par");
    try testing.expectEqual(@as(usize, 3), c.lineCount());
    try testing.expectEqualStrings("A", c.lineSlice(0).?);
    c.flush();
    try testing.expectEqualStrings("B", c.lineSlice(0).?);
    try testing.expectEqualStrings("par", c.lineSlice(2).?);
}

test "Console: flush with nothing partial adds no line" {
    var c = ConsoleTyped(3, 8, 8).init();
    c.appendLine("A");
    c.flush();
    try testing.expectEqual(@as(usize, 1), c.lineCount());
    c.append("p");
    c.flush();
    c.flush();
    try testing.expectEqual(@as(usize, 2), c.lineCount());
}

test "Console: Up/Down arrow keys scroll the viewport" {
    var c = ConsoleTyped(8, 32, 32).init();
    for (0..5) |_| c.appendLine("line");
    _ = c.control.keystroke(Keystroke.key(.arrow_up)); // Up
    _ = c.control.keystroke(Keystroke.key(.arrow_up)); // Up
    try testing.expectEqual(@as(usize, 2), c.scroll_up);
    _ = c.control.keystroke(Keystroke.key(.arrow_down)); // Down
    try testing.expectEqual(@as(usize, 1), c.scroll_up);
}

test "Console: scroll clamps — cannot scroll past lineCount-1" {
    var c = ConsoleTyped(4, 8, 8).init();
    c.appendLine("A");
    c.appendLine("B");
    c.appendLine("C");
    // Hammer Up past the end
    for (0..20) |_| c.scrollUp(1);
    try testing.expect(c.scroll_up <= 2); // capped at lineCount-1
}

test "Console: render — scrollback above, input row at bottom" {
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();

    var c = ConsoleTyped(8, 32, 32).init();
    c.prompt = "$ ";
    c.appendLine("output");
    _ = c.control.keystroke(Keystroke.char('c'));
    _ = c.control.keystroke(Keystroke.char('m'));
    _ = c.control.keystroke(Keystroke.char('d'));

    _ = c.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    c.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    c.control.focused = true;
    c.control.render(&s);

    // Row 0: "output" in scrollback
    try testing.expectEqualStrings("o", s.at(0, 0).glyph());
    // Row 4 (last): prompt then "cmd"
    try testing.expectEqualStrings("$", s.at(0, 4).glyph());
    try testing.expectEqualStrings(" ", s.at(1, 4).glyph());
    try testing.expectEqualStrings("c", s.at(2, 4).glyph());
    try testing.expectEqualStrings("m", s.at(3, 4).glyph());
    try testing.expectEqualStrings("d", s.at(4, 4).glyph());
}

test "Console: render — w=0 or h=0 is a no-op" {
    var c = Console.init();
    c.control.arrange(.{ .x = 0, .y = 0, .w = 0, .h = 0 });
    var s = try Surface.init(testing.allocator, 4, 4);
    defer s.deinit(testing.allocator);
    c.control.render(&s); // must not panic or write
    try testing.expectEqualStrings(" ", s.at(0, 0).glyph());
}

test "Console: role = .region, focusable, no native widget" {
    const c = Console.init();
    try testing.expectEqual(core.Role.region, c.control.role);
    try testing.expect(c.control.takesKeys());
    try testing.expect(c.control.nativeWidget() == null);
}

// ── unicode caret-width tests ─────────────────────────────────────────────────────────────────────

test "Console: caret advances by display width for wide (double-width) chars" {
    // U+4E2D '中' is CJK (3 UTF-8 bytes, display width 2).
    // Byte offset after inserting it = 3; display column = 2.
    // With unicode correction: caret_x = prompt_width + 2.
    // Without it: caret_x = prompt_width + 3 (wrong).
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();

    var c = ConsoleTyped(4, 32, 32).init();
    c.prompt = "> "; // prompt width = 2
    // Insert U+4E2D via keystroke (codepoint 0x4E2D).
    _ = c.control.keystroke(Keystroke.char(0x4E2D));
    // ed.caret = 3 bytes, displayWidth("中"[0..3]) = 2.
    try testing.expectEqual(@as(usize, 3), c.ed.caret); // byte offset is 3
    try testing.expectEqual(@as(u16, 2), unicode.displayWidth(c.input[0..c.ed.caret])); // display width is 2

    _ = c.control.measure(.{ .w = 20, .h = 3 }, core.layout.cell);
    c.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 3 });
    var s = try Surface.init(testing.allocator, 20, 3);
    defer s.deinit(testing.allocator);
    c.control.focused = true;
    c.control.render(&s);

    // Input row is row 2 (h=3, input at bottom = row 2).
    // Prompt "> " takes cols 0-1; wide char at cols 2-3 (width 2); caret at col 4.
    // (Without the fix the caret would be at col 5 — byte offset 3 + prompt 2.)
    try testing.expectEqualStrings("|", s.at(4, 2).glyph());
}

test "Console: caret advances correctly for ASCII chars (byte == display width)" {
    // ASCII chars: 1 byte = 1 display column.  The fix must not regress these.
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();

    var c = ConsoleTyped(4, 32, 32).init();
    c.prompt = "$ "; // prompt width = 2
    _ = c.control.keystroke(Keystroke.char('A'));
    _ = c.control.keystroke(Keystroke.char('B'));
    // Caret byte offset = 2, display width = 2 — same result, both paths agree.
    try testing.expectEqual(@as(usize, 2), c.ed.caret);
    try testing.expectEqual(@as(u16, 2), unicode.displayWidth(c.input[0..c.ed.caret]));

    _ = c.control.measure(.{ .w = 20, .h = 3 }, core.layout.cell);
    c.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 3 });
    var s = try Surface.init(testing.allocator, 20, 3);
    defer s.deinit(testing.allocator);
    c.control.focused = true;
    c.control.render(&s);

    // Prompt cols 0-1; 'A' at col 2; 'B' at col 3; caret at col 4.
    try testing.expectEqualStrings("|", s.at(4, 2).glyph());
}

// ── S5: native pixel paint — Console (self-rendered terminal pane: sunken frame + scrollback + input) ─

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;

test "Console native paint: a sunken frame + a scrollback text pixel + the input caret" {
    var c = ConsoleTyped(16, 32, 32).init();
    c.prompt = "> ";
    c.appendLine("hello");
    _ = c.control.keystroke(Keystroke.char('x')); // input buffer "x", caret at 1
    c.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 48 };
    c.control.focused = true;

    var ps = try PixelSurface.init(testing.allocator, 120, 48);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 48 });
    c.control.paint(&painter, c.control.rect, &pxt.native_theme);

    // Sunken frame: top-left reads the calculated shadow (a fixed darken of the lit edge).
    const lit = pxt.rgbaOf(.cyan, false); // bevel_light (the LIT edge)
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct);
    try testing.expectEqual(shadow, ps.get(0, 0)); // shadow top-left (sunken)

    // A scrollback glyph inks fg (green) somewhere in the top row band (inset by bevel+pad = 6, lh = 8).
    const fg = pxt.rgbaOf(.green, false);
    const pad: u32 = 6;
    const lh: u32 = 8;
    var found_text = false;
    var x: u32 = pad;
    while (x < pad + 5 * 8) : (x += 1) {
        var y: u32 = pad;
        while (y < pad + lh) : (y += 1) {
            if (ps.get(x, y) == fg) {
                found_text = true;
                break;
            }
        }
        if (found_text) break;
    }
    try testing.expect(found_text); // the scrollback line "hello" is drawn

    // The input caret (accent) is present in the bottom input row band.
    const accent = pxt.rgbaOf(.yellow, false);
    const total_rows: u32 = (48 - 2 * pad) / lh; // = 4
    const input_ty = pad + (total_rows - 1) * lh; // bottom row band
    var found_caret = false;
    x = pad;
    while (x < 120 - pad) : (x += 1) {
        var y: u32 = input_ty;
        while (y < input_ty + lh) : (y += 1) {
            if (ps.get(x, y) == accent) {
                found_caret = true;
                break;
            }
        }
        if (found_caret) break;
    }
    try testing.expect(found_caret); // the caret affordance is visible in native mode
}

test "Console native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var c = ConsoleTyped(16, 32, 32).init();
    c.appendLine("data");
    c.control.rect = .{ .x = 0, .y = 0, .w = 120, .h = 48 };
    try testing.expect(!c.control.paintEngages(&pxt.cell_only_theme));
    var ps = try PixelSurface.init(testing.allocator, 120, 48);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 120, .h = 48 });
    c.control.paint(&painter, c.control.rect, &pxt.cell_only_theme);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Console native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();

    var c = ConsoleTyped(16, 32, 32).init();
    c.prompt = "$ ";
    c.appendLine("output");
    _ = c.control.keystroke(Keystroke.char('c'));
    _ = c.control.keystroke(Keystroke.char('m'));
    _ = c.control.keystroke(Keystroke.char('d'));
    _ = c.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    c.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    c.control.focused = true;
    c.control.render(&s);
    // Same expectations as the pre-paint "render — scrollback above, input row at bottom" test.
    try testing.expectEqualStrings("o", s.at(0, 0).glyph());
    try testing.expectEqualStrings("$", s.at(0, 4).glyph());
    try testing.expectEqualStrings("c", s.at(2, 4).glyph());
    try testing.expectEqualStrings("d", s.at(4, 4).glyph());
}

test "Console native scroll: the painted top scrollback row follows scroll_up (mirrors the cell window)" {
    var c = ConsoleTyped(32, 32, 32).init();
    var buf: [8]u8 = undefined;
    for (0..10) |i| {
        const sl = std.mem.print(&buf, "line{d}", .{i}) catch unreachable;
        c.appendLine(sl);
    }
    // pad = 6, lh = 8. h = 48 → inner.h = 36 → total_rows = 4 → sb_rows = 3.
    const W: u32 = 120;
    const H: u32 = 48;
    c.control.rect = .{ .x = 0, .y = 0, .w = @intCast(W), .h = @intCast(H) };
    c.scrollUp(2); // scroll_up = 2

    // Window math (mirrored in paintFn): count = 10, view_end = 8, view_start = 8 - 3 = 5.
    // So the TOP visible scrollback row is line index 5 = "line5".
    var ps = try PixelSurface.init(testing.allocator, W, H);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = W, .h = H });
    c.control.paint(&painter, c.control.rect, &pxt.native_theme);

    // Reference: draw ONLY the expected top line at the inner origin (pad, pad) into a fresh surface.
    var ref = try PixelSurface.init(testing.allocator, W, H);
    defer ref.deinit(testing.allocator);
    const pad: u32 = 6;
    const lh: u32 = 8;
    const fg = pxt.rgbaOf(.green, false);
    const bg = pxt.rgbaOf(.black, true); // 0x000000
    ref.drawTextPixel(pad, pad, W, H, c.lineSlice(5).?, fg, bg);
    try testing.expectEqualStrings("line5", c.lineSlice(5).?); // sanity: the offset we expect

    // The top scrollback row band must match the reference byte-for-byte (the window honoured scroll_up).
    var y: u32 = pad;
    while (y < pad + lh) : (y += 1) {
        var x: u32 = pad;
        while (x < W - pad) : (x += 1) {
            try testing.expectEqual(ref.get(x, y), ps.get(x, y));
        }
    }
}

test "Console wheel: scrolls the scrollback by lines (up holds it), down returns to follow, declines at the ends" {
    var c = ConsoleTyped(16, 8, 8).init();
    for ([_][]const u8{ "a", "b", "c", "d", "e", "f", "g", "h" }) |l| c.appendLine(l);
    c.control.rect = .{ .x = 0, .y = 0, .w = 8, .h = 5 };
    const wheel = c.control.on_wheel.?;
    try testing.expect(!wheel(&c.control, .{ .dy = 360 })); // already at the newest
    try testing.expect(wheel(&c.control, .{ .dy = -360 })); // a detent up: three lines
    try testing.expectEqual(@as(usize, 3), c.scroll_up);
    try testing.expect(wheel(&c.control, .{ .dy = 120 }));
    try testing.expectEqual(@as(usize, 2), c.scroll_up);
    try testing.expect(wheel(&c.control, .{ .dy = 1200 }));
    try testing.expectEqual(@as(usize, 0), c.scroll_up);
    try testing.expect(wheel(&c.control, .{ .dy = -120000 }));
    try testing.expectEqual(@as(usize, 7), c.scroll_up); // the oldest line is the top
    try testing.expect(!wheel(&c.control, .{ .dy = -120 }));
}

test "Console wheel: a page unit pages by rows - 2; minInt dy does not overflow; partial deltas are taken until the limit" {
    var c = ConsoleTyped(16, 8, 8).init();
    for (0..12) |_| c.appendLine("l");
    c.control.rect = .{ .x = 0, .y = 0, .w = 8, .h = 6 };
    c.control.last_ctx = core.layout.cell;
    const wheel = c.control.on_wheel.?;
    try testing.expect(wheel(&c.control, .{ .dy = -120, .unit = .page }));
    try testing.expectEqual(@as(usize, 4), c.scroll_up); // rows 6 - 2
    try testing.expect(wheel(&c.control, .{ .dy = std.math.minInt(i32), .unit = .page }));
    try testing.expectEqual(@as(usize, 11), c.scroll_up);
    try testing.expect(!wheel(&c.control, .{ .dy = std.math.minInt(i32), .unit = .page }));
    // A fraction of a line, in the middle of the range, is consumed (kept for the next delta).
    c.scroll_up = 5;
    try testing.expect(wheel(&c.control, .{ .dy = -30 }));
    try testing.expectEqual(@as(usize, 5), c.scroll_up);
    // At the oldest line, a fraction passes outward.
    c.scroll_up = 11;
    try testing.expect(!wheel(&c.control, .{ .dy = -30 }));
}

test "Console: '!' and '\"' are typed text, real PgUp/PgDn page the scrollback" {
    var c = Console.init();
    for (0..40) |_| c.appendLine("line");
    try testing.expect(c.control.keystroke(Keystroke.char('!')));
    try testing.expect(c.control.keystroke(Keystroke.char('"')));
    try testing.expectEqualStrings("!\"", c.inputSlice());
    try testing.expectEqual(@as(usize, 0), c.scroll_up);
    try testing.expect(c.control.keystroke(Keystroke.key(.page_up)));
    try testing.expectEqual(@as(usize, 10), c.scroll_up);
    try testing.expect(c.control.keystroke(Keystroke.key(.page_down)));
    try testing.expectEqual(@as(usize, 0), c.scroll_up);
}

test "Console: a Private Use scalar is text" {
    var c = Console.init();
    try testing.expect(c.control.on_keystroke != null);
    try testing.expect(c.control.keystroke(Keystroke.char(0xF004)));
    try testing.expectEqualStrings("\u{F004}", c.inputSlice());
}

// ── IME composition (b11 M1) ─────────────────────────────────────────────────────────────────────

test "Console: the preedit is drawn on the input row at the caret, underlined, and is not in the input" {
    var c = Console.init();
    c.setInput("ab");
    _ = edit.moveTo(&c.ed, 1, false);
    c.control.focused = true;
    c.control.last_ctx = core.layout.cell;
    c.control.rect = .{ .x = 0, .y = 0, .w = 20, .h = 3 };
    try testing.expect(c.control.setPreedit("にほ", .{ .start = 6, .end = 6 }));
    var s = try Surface.init(testing.allocator, 20, 3);
    defer s.deinit(testing.allocator);
    c.control.render(&s);
    try testing.expectEqualStrings("a", s.at(2, 2).glyph());
    try testing.expectEqualStrings("に", s.at(3, 2).glyph());
    try testing.expect(s.at(3, 2).underline and s.at(4, 2).underline);
    try testing.expect(!s.at(2, 2).underline);
    try testing.expectEqualStrings("ほ", s.at(5, 2).glyph());
    try testing.expectEqualStrings("|", s.at(7, 2).glyph());
    try testing.expectEqualStrings("b", s.at(8, 2).glyph());
    try testing.expectEqualStrings("ab", c.inputSlice());
    // The caret rect (where the IME window opens) follows the preedit cursor: "> " + "a" + "に" + "ほ".
    try testing.expectEqual(@as(u16, 2 + 1 + 2 + 2), c.control.vtable.text_caret.?(&c.control).x);
}

test "Console: a key, setInput and an empty preedit each clear the preedit" {
    var c = Console.init();
    _ = c.control.setPreedit("に", null);
    try testing.expect(c.preedit.active());
    _ = c.control.keystroke(Keystroke.key(.arrow_left));
    try testing.expect(!c.preedit.active());
    _ = c.control.setPreedit("に", null);
    c.setInput("x");
    try testing.expect(!c.preedit.active());
    _ = c.control.setPreedit("に", null);
    _ = c.control.setPreedit("", null);
    try testing.expect(!c.preedit.active());
}

test "Console: semanticScroll puts a scrollback line at the top or bottom of the rows shown, and the view and rows shown say so" {
    var c = Console.init();
    for ([_][]const u8{ "a", "b", "c", "d", "e", "f", "g", "h" }) |l| c.appendLine(l);
    c.control.rect = .{ .x = 0, .y = 0, .w = 20, .h = 4 }; // three scrollback rows and the input row
    const f = c.control.vtable.semanticScroll.?;
    f(&c.control, 2, true); // "b" first
    var sc = c.control.vtable.semanticCaret.?(&c.control);
    try testing.expectEqual(@as(usize, 2), sc.view);
    try testing.expectEqual(@as(usize, 3), sc.view_rows); // the input row is no row of the text
    f(&c.control, 10, false); // "f" (offset 10) last: "d" "e" "f"
    try testing.expectEqual(@as(usize, 6), c.control.vtable.semanticCaret.?(&c.control).view);
    f(&c.control, 14, true); // "h" first: there is nothing after it, so the last rows
    sc = c.control.vtable.semanticCaret.?(&c.control);
    try testing.expectEqual(@as(usize, 10), sc.view); // "f" "g" "h"
    try testing.expectEqual(@as(usize, 0), c.scroll_up);
    f(&c.control, 0, true);
    try testing.expectEqual(@as(usize, 0), c.control.vtable.semanticCaret.?(&c.control).view);
}

test "Console: the rows drawn are the committed lines, so a short or scrolled-up scrollback does not overcount, and the partial line is not drawn" {
    var c = Console.init();
    c.appendLine("a");
    c.appendLine("b");
    c.appendLine("c");
    c.control.rect = .{ .x = 0, .y = 0, .w = 20, .h = 10 }; // nine scrollback rows, three lines
    var sc = c.control.vtable.semanticCaret.?(&c.control);
    try testing.expectEqual(@as(usize, 3), sc.view_rows.?);
    try testing.expect(sc.tail_row == null); // a Console's input row is no part of its text
    c.scrollUp(1); // "a" and "b" are drawn
    sc = c.control.vtable.semanticCaret.?(&c.control);
    try testing.expectEqual(@as(usize, 2), sc.view_rows.?);
    try testing.expectEqual(@as(usize, 0), sc.view);
    c.scrollDown(1);
    c.append("par"); // a partial line is never drawn: it is not among the rows
    try testing.expectEqual(@as(usize, 3), c.control.vtable.semanticCaret.?(&c.control).view_rows.?);
    var empty = Console.init();
    empty.control.rect = c.control.rect;
    try testing.expectEqual(@as(usize, 0), empty.control.vtable.semanticCaret.?(&empty.control).view_rows.?);
}
