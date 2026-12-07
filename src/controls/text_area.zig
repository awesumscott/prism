//! `TextArea` — a multi-line editable text field.
//!
//! **Buffer model**: owns a fixed-capacity inline store: `max_lines` lines, each up to `line_cap`
//! bytes of UTF-8. No heap allocation. Use `TextAreaTyped(max_lines, line_cap)` for custom sizes;
//! `TextArea` is the default (16 lines × 128 bytes each).
//!
//! **Caret**: `(row, col)` in byte coordinates — `col` is a byte offset within the current line,
//! always at a UTF-8 sequence boundary.
//!
//! **Editing**: printable Unicode inserts at caret; Backspace (`^H` / `0x7F`) deletes one scalar
//! left, joining lines at col 0; Enter splits the line at caret; Left/Right move within a line;
//! Up/Down move across lines with column clamping; Home/End jump to line bounds.
//!
//! **Reactivity**: `on_change` callback fires on every mutation. `out_sig` (`Signal([]const u8)`)
//! carries the full multi-line content on every change: all lines joined with `\n`, written into an
//! inline `sig_buf` owned by the control. Bind via `bindOutput`. The signal slice is valid until
//! the next mutation. Single-line access is via `lineSlice`.
//!
//! **Semantic face**: `role = .field`, focusable. Maps to `WidgetKind.textarea` (win32 P3 01KXK2Q77,
//! mirroring `TextInput`'s single-line `.edit` mapping): `widgetFn` serializes the active lines CRLF-
//! joined into `native_buf` (a scratch field distinct from the `\n`-joined `sig_buf` the outbound Signal
//! uses). The push is model → native `SetWindowTextW`; the user's typing comes back on EN_CHANGE through
//! `Control.native_edit` (`on_change` / `out_sig` fire, as `TextInput`'s do), and the next sync skips a push
//! of text the EDIT already holds.
//!
//! **Keys not consumed**: Tab, Escape (so a FocusRing can act on them).

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const unicode = @import("../text/unicode.zig");
const pointer = @import("../input/pointer.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;

/// A multi-line editable text field with a fixed inline buffer.
/// `max_lines` = maximum number of lines; `line_cap` = max bytes per line.
pub fn TextAreaTyped(comptime max_lines: usize, comptime line_cap: usize) type {
    return struct {
        const Self = @This();

        control: Control,
        /// Line storage: fixed array of fixed-capacity line buffers.
        lines: [max_lines][line_cap]u8 = undefined,
        /// Valid byte count for each line.
        line_len: [max_lines]usize = @splat(0),
        /// Number of active lines (≥ 1; starts at 1 with one empty line).
        num_lines: usize = 1,
        /// Caret row (0-based, < num_lines).
        caret_row: usize = 0,
        /// Caret byte offset within the current line (0 ≤ caret_col ≤ line_len[caret_row]).
        caret_col: usize = 0,
        /// Per-instance foreground override; `.default` ⇒ use `s.theme.color(.fg)`.
        fg: Color = .default,
        /// LOG stance (01KZYVNE8 — the chat-log contract; both default off, the editor behavior):
        /// `follow_tail` windows the cell render to the LAST rows that fit the rect (an appended
        /// line is always visible) and tells the native backend to scroll-to-end after each text
        /// push; `read_only` realizes the native EDIT read-only (cell-face read-only-ness is the
        /// host simply not putting the log in its focus ring).
        follow_tail: bool = false,
        read_only: bool = false,
        /// Log scrollback-paging (01KZZ6HWB; anchor reshaped by 01M00N960). The paged-up viewport is
        /// anchored to a LINE IDENTITY, not to a distance from the tail: `anchor_seq` names the
        /// monotonic sequence number of the FIRST VISIBLE line, and `null` means pinned to the tail
        /// (the plain follow_tail behavior — new arrivals stay visible).
        ///
        /// *Why identity and not an offset.* v1 stored lines-from-the-tail because that is trivially
        /// stable under `appendLine`'s drop-oldest eviction, and accepted a documented cost: every
        /// arrival slid a paged-up reader's window by one line, so the text someone was mid-way
        /// through reading crawled upward under them. Measured on the 1000HA (2026-08-14) and RULED
        /// (Scott, 2026-08-25): when the reader has paged up, an arriving line must NOT move what
        /// they are looking at — the behavior every shipped pager has (`less` after an interrupt,
        /// tmux copy-mode, terminal scrollback). What the v1 note actually ruled out was a raw line
        /// INDEX, which does slide as the ring shifts; a monotonic SEQUENCE does not, because it
        /// names the line itself rather than its position. `firstVisible` below clamps a seq whose
        /// line has since been evicted to the oldest line still held, so the anchor can never dangle.
        ///
        /// Consumed by BOTH software faces (cell render + pixel paint); the win32 native EDIT owns
        /// its own scroll state instead (the backend EM_SCROLLs it directly — the TextInput one-way
        /// model precedent). Only meaningful under `follow_tail` (the log stance; the editor default
        /// has no viewport scrolling at all).
        anchor_seq: ?u64 = null,
        /// Sequence number the NEXT appended line will carry. Monotonic for the control's lifetime
        /// (never reset by eviction), so `next_seq - num_lines` is always the oldest live line's seq.
        next_seq: u64 = 0,
        /// Viewport height in LINES as last seen by a software render/paint pass — what one PgUp/
        /// PgDn stride means. Written by renderFn/paintFn (scratch-state mutation through *const,
        /// the widgetFn/ScrollViewer precedent); 0 until the first pass (pageUp strides ≥1 anyway).
        last_view_rows: usize = 0,
        /// The wheel's remainder, in 120ths of a line.
        wheel_acc: pointer.WheelAccum = .{},
        /// Optional callback fired on every edit. Receives the control and its opaque ctx.
        on_change: ?*const fn (*Control, ctx: ?*anyopaque) void = null,
        /// Optional outbound signal. Every edit serialises all lines (joined by `\n`) into `sig_buf`
        /// and calls `out_sig.set(sig_buf[0..sig_len])`. Bind via `bindOutput`.
        out_sig: ?*Signal([]const u8) = null,
        /// Internal buffer for the signal value: max_lines × (line_cap + 1) bytes (line + '\n').
        sig_buf: [max_lines * (line_cap + 1)]u8 = undefined,
        /// Valid byte count in `sig_buf` (updated on every notifyChange that has an out_sig).
        sig_len: usize = 0,
        /// Native-widget serialization scratch (win32 P3): all active lines CRLF-joined (`\r\n` — the
        /// win32 multiline EDIT control's line-break convention; a bare `\n` is not reliably treated as a
        /// line break by WM_SETTEXT on a plain ES_MULTILINE edit). Populated on-demand by `widgetFn`,
        /// independent of `sig_buf` above (which is `\n`-joined for the outbound Signal — a different
        /// consumer). Sized for the worst case: every line at `line_cap`, plus 2 CRLF bytes per line.
        native_buf: [max_lines * (line_cap + 2)]u8 = undefined,

        const vtable = Control.VTable{
            .measure = measureFn,
            .arrange = core.noopArrange,
            .render = renderFn,
            .children = core.noopChildren,
            .paint = paintFn,
            .text_caret = caretFn,
            .text_multiline = multilineFn,
            .widget = widgetFn, // win32 P3 01KXK2Q77 — WidgetKind.textarea (see the file-header doc comment)
            .owner_draw = true,
        };

        /// The caret's rect in the unit last measured in: the active row's width before `caret_col`,
        /// the row's offset within the window both faces draw (the follow_tail tail window included).
        fn multilineFn(_: *const Control) bool {
            return true;
        }

        fn caretFn(c: *const Control) Rect {
            const self: *const Self = @fieldParentPtr("control", c);
            const ctx = c.last_ctx orelse return .{};
            const pad: u16 = if (ctx.pixel) |m| m.bevel_width +| m.control_pad else 0;
            const lh: u16 = @max(1, ctx.line_height);
            const rows: usize = @max(1, (c.rect.h -| pad -| pad) / lh);
            const first: usize = if (self.follow_tail) self.firstVisible(rows) else 0;
            const line = self.lineSlice(self.caret_row);
            const before = line[0..@min(self.caret_col, line.len)];
            const vis: u16 = @intCast(@min(self.caret_row -| first, std.math.maxInt(u16)));
            return .{
                .x = c.rect.x +| pad +| ctx.textWidth(before),
                .y = c.rect.y +| pad +| vis *| lh,
                .w = ctx.textWidth("|"),
                .h = ctx.line_height,
            };
        }

        /// The native-widget projection (win32 P3): `.textarea`, carrying all active lines CRLF-joined
        /// into `native_buf` (see its doc comment for why CRLF, not the outbound Signal's `\n`).
        fn widgetFn(c: *const Control) core.NativeWidget {
            const self: *Self = @constCast(@fieldParentPtr("control", c)); // scratch-buffer mutation, like ScrollViewer.renderFn
            var pos: usize = 0;
            for (0..self.num_lines) |ri| {
                const line = self.lineSlice(ri);
                const room = self.native_buf.len -| pos;
                const n = @min(line.len, room);
                @memcpy(self.native_buf[pos..][0..n], line[0..n]);
                pos += n;
                if (ri + 1 < self.num_lines and pos + 1 < self.native_buf.len) {
                    self.native_buf[pos] = '\r';
                    self.native_buf[pos + 1] = '\n';
                    pos += 2;
                }
            }
            return .{
                .kind = .textarea,
                .text = self.native_buf[0..pos],
                .follow_tail = self.follow_tail,
                .read_only = self.read_only,
            };
        }

        /// Append one line at the END (the LOG api, 01KZYVNE8): fills the initial empty line first,
        /// then grows; at `max_lines` the OLDEST line is dropped (a shift — the log is a ring in
        /// spirit, an array in storage). Truncates to `line_cap`. Fires the change plumbing like any
        /// edit (invalidate + on_change + out_sig), so every face repaints/pushes.
        pub fn appendLine(self: *Self, txt: []const u8) void {
            const row = blk: {
                if (self.num_lines == 1 and self.line_len[0] == 0) break :blk 0; // the fresh empty line
                if (self.num_lines < max_lines) {
                    self.num_lines += 1;
                    break :blk self.num_lines - 1;
                }
                // Full: drop the oldest (shift every line up one slot).
                for (1..max_lines) |i| {
                    @memcpy(self.lines[i - 1][0..self.line_len[i]], self.lines[i][0..self.line_len[i]]);
                    self.line_len[i - 1] = self.line_len[i];
                }
                break :blk max_lines - 1;
            };
            self.next_seq += 1; // every appended line gets the next monotonic seq (never reset by eviction)
            const n = @min(txt.len, line_cap);
            @memcpy(self.lines[row][0..n], txt[0..n]);
            self.line_len[row] = n;
            self.caret_row = row;
            self.caret_col = n;
            self.notifyChange();
        }

        /// Why `setText` refused: a line longer than `line_cap`, or more lines than `max_lines`.
        pub const SetTextError = error{ TooLong, TooManyLines };

        /// Replace the WHOLE document with `text` (`\n`-separated), as one atomic edit: the text is validated
        /// first (a rejected set leaves the control untouched), then every state field returns to its
        /// fresh-construction value and the lines are written straight into their rows -- never through
        /// `appendLine`, whose "fill the fresh empty line first" rule would swallow a leading empty line
        /// (`"\nb"` read back as `"b"`) and drift `next_seq`. The caret lands at the end of the last line;
        /// `next_seq` ends at the line count, so `oldestSeq` is 0 again. Notifies ONCE (invalidate + on_change +
        /// out_sig), not once per line.
        pub fn setText(self: *Self, text: []const u8) SetTextError!void {
            var n: usize = 0;
            var it = std.mem.splitScalar(u8, text, '\n');
            while (it.next()) |line| {
                if (line.len > line_cap) return error.TooLong;
                n += 1;
            }
            if (n > max_lines) return error.TooManyLines;
            var row: usize = 0;
            it = std.mem.splitScalar(u8, text, '\n');
            while (it.next()) |line| : (row += 1) {
                @memcpy(self.lines[row][0..line.len], line);
                self.line_len[row] = line.len;
            }
            self.num_lines = n;
            self.caret_row = n - 1;
            self.caret_col = self.line_len[n - 1];
            self.next_seq = n;
            self.anchor_seq = null;
            self.last_view_rows = 0;
            self.wheel_acc = .{};
            self.sig_len = 0;
            self.notifyChange();
        }

        /// The seq of the oldest line still held. `next_seq` counts every line ever appended and
        /// eviction only ever drops from the FRONT, so the live window is always the last
        /// `num_lines` sequence numbers.
        fn oldestSeq(self: *const Self) u64 {
            return self.next_seq -| @as(u64, self.num_lines);
        }

        /// The index of the first line to draw, for a viewport `rows` tall — the ONE place the
        /// anchor is resolved, shared by both software faces so the cell and pixel projections can
        /// never disagree about what "paged up" shows. Pinned (`anchor_seq == null`) windows the
        /// tail; anchored windows resolve the seq to an index and CLAMP it: below the oldest live
        /// line (the anchored line has been evicted) sits at the oldest line still held, and past
        /// the last full screen sits at the tail, so the anchor can neither dangle nor scroll past
        /// the end.
        fn firstVisible(self: *const Self, rows: usize) usize {
            if (self.num_lines <= rows) return 0;
            const max_first = self.num_lines - rows; // the tail-pinned window
            const seq = self.anchor_seq orelse return max_first;
            const oldest = self.oldestSeq();
            if (seq <= oldest) return 0; // anchored line evicted — hold at the oldest we still have
            return @min(seq - oldest, max_first);
        }

        /// Page the log viewport up one viewport-stride (the host routes PgUp here — a log is
        /// read-only and outside the focus ring, so the key arrives via the host, never on_keystroke).
        /// Clamped so the window never pages above the first line. Software faces only (see
        /// `anchor_seq`); the win32 native EDIT is EM_SCROLLed by the backend instead.
        pub fn pageUp(self: *Self) void {
            const stride = @max(1, self.last_view_rows);
            const first = self.firstVisible(stride); // where the view sits now, pinned or not
            const target = first -| stride;
            self.anchor_seq = self.oldestSeq() + target; // anchor the LINE, not its distance from the tail
            self.control.invalidate(.visual);
        }

        /// Page the log viewport down one viewport-stride; reaching (or passing) the tail RE-PINS it
        /// (`anchor_seq` back to null → plain follow_tail resumes and new arrivals stay visible).
        pub fn pageDown(self: *Self) void {
            const stride = @max(1, self.last_view_rows);
            const first = self.firstVisible(stride);
            const target = first + stride;
            if (self.num_lines <= stride or target >= self.num_lines - stride) {
                self.anchor_seq = null; // reached the tail: follow it again
            } else {
                self.anchor_seq = self.oldestSeq() + target;
            }
            self.control.invalidate(.visual);
        }

        /// Scroll the log viewport by `delta` lines (positive toward the tail), through the same anchor
        /// `pageUp`/`pageDown` set: reaching the tail re-pins it. True when the first visible line moved,
        /// false at either end or when nothing overflows the viewport (or before the first render, when
        /// the viewport height is not yet known).
        pub fn scrollLines(self: *Self, delta: i32) bool {
            const rows = self.last_view_rows;
            if (rows == 0 or self.num_lines <= rows) return false;
            const max_first: i64 = @intCast(self.num_lines - rows);
            const first: i64 = @intCast(self.firstVisible(rows));
            const target = std.math.clamp(first + delta, 0, max_first);
            if (target == first) return false;
            self.anchor_seq = if (target >= max_first) null else self.oldestSeq() + @as(u64, @intCast(target));
            self.control.invalidate(.visual);
            return true;
        }

        /// The wheel pages the log (`follow_tail`) by lines; the editor face has no viewport scrolling and
        /// declines. A line is one row (one pixel line in the native look), a page the viewport less a line.
        fn onWheel(c: *Control, ev: pointer.WheelEvent) bool {
            const self: *Self = @fieldParentPtr("control", c);
            if (!self.follow_tail) return false;
            const px: i32 = if (c.last_ctx) |lc| (if (lc.pixel != null) @max(lc.line_height, 1) else 1) else 1;
            const d = self.wheel_acc.take(ev.dy, ev.unit, .{
                .per_line = 1,
                .per_page = @intCast(@max(self.last_view_rows, 2) - 1),
                .px_per_unit = px,
            });
            if (d == 0) return false;
            if (self.scrollLines(d)) return true;
            self.wheel_acc.reset();
            return false;
        }

        /// Initialise with one empty line.
        ///
        /// BY VALUE — costs ~2·`@sizeOf(Self)` of stack in an unoptimised build (the named local plus
        /// the return slot; the caller's assignment temporary is a third copy). Fine for the stock
        /// `TextArea` (16×128); NOT fine for a big instantiation on a small stack — see `initInPlace`,
        /// which any `Self` above a few KiB should use instead.
        pub fn init() Self {
            var self: Self = undefined;
            self.initInPlace();
            return self;
        }

        /// `init`, written straight into `self` — the form a LARGE instantiation must use.
        ///
        /// Assigning the aggregate literal through the pointer makes `self.*` the result location, so
        /// nothing `Self`-sized is materialised on the stack at all; `init`'s by-value shape puts two
        /// copies in its own frame and a third in its caller's. Measured 2026-09-16 on `commlink`'s
        /// `TextAreaTyped(200, 256)` (~155 KiB) in a `-Doptimize=debug` build: `init` 310,340 B and its
        /// caller `buildTree` 158,204 B, a 468 KiB chain against Enix's 256 KiB ring-3 stack ceiling
        /// (`STACK_MAX`, `wire/pm.zig`) — the process could not have started. `initInPlace` is 0 B.
        pub fn initInPlace(self: *Self) void {
            self.* = .{
                .control = .{
                    .vtable = &vtable,
                    .role = .field,
                    .on_keystroke = onKeystroke,
                    .on_wheel = onWheel,
                    .accepts_text = true,
                    .native_edit = nativeEditHook,
                },
            };
            // zero-init the first line
            self.lines[0] = @splat(0);
        }

        /// `Control.native_edit` adapter: the native multiline EDIT's user-typed text (CRLF or LF line
        /// breaks) replaces every line through the typed-edit path (`on_change` + `out_sig` fire). Lines
        /// beyond `max_lines` are dropped and each line is cut to `line_cap` at a scalar boundary, like
        /// every other write into the fixed store. The caret goes to the end of the last line.
        fn nativeEditHook(c: *Control, txt: []const u8) bool {
            const self: *Self = @fieldParentPtr("control", c);
            var n: usize = 0;
            var it = std.mem.splitScalar(u8, txt, '\n');
            while (it.next()) |raw| {
                if (n == max_lines) break;
                const line = std.mem.trimEnd(u8, raw, "\r");
                var take = @min(line.len, line_cap);
                while (take > 0 and take < line.len and (line[take] & 0xC0) == 0x80) take -= 1;
                @memcpy(self.lines[n][0..take], line[0..take]);
                self.line_len[n] = take;
                n += 1;
            }
            self.num_lines = @max(n, 1);
            self.caret_row = self.num_lines - 1;
            self.caret_col = self.line_len[self.caret_row];
            self.notifyChange();
            return true;
        }

        /// Byte slice for line `row` (read-only).
        pub fn lineSlice(self: *const Self, row: usize) []const u8 {
            return self.lines[row][0..self.line_len[row]];
        }

        /// Wire an outbound signal: future edits serialise all lines into the internal `sig_buf`
        /// (lines joined by `\n`) and call `sig.set(current_content)`.
        pub fn bindOutput(self: *Self, sig: *Signal([]const u8)) void {
            self.out_sig = sig;
        }

        // ── UTF-8 helpers ────────────────────────────────────────────────────────────────────────────
        // `nextScalar`/`prevScalar` now live on `text/unicode.zig` (reuse-sweep 2026-08-11, shared
        // with `console.zig`/`text_input.zig`). Thin aliases kept so the call sites below read the
        // same as before the extraction.
        const nextScalar = unicode.nextScalar;
        const prevScalar = unicode.prevScalar;

        // ── editing primitives ────────────────────────────────────────────────────────────────────────

        /// Insert UTF-8 encoded bytes at caret within the current line. Silently ignores if buffer full.
        fn lineInsert(self: *Self, encoded: []const u8) void {
            const row = self.caret_row;
            const col = self.caret_col;
            const cur_len = self.line_len[row];
            if (cur_len + encoded.len > line_cap) return;
            // shift tail right
            if (col < cur_len) {
                const tail = cur_len - col;
                @memmove(self.lines[row][col + encoded.len ..][0..tail], self.lines[row][col..][0..tail]);
            }
            @memcpy(self.lines[row][col..][0..encoded.len], encoded);
            self.line_len[row] += encoded.len;
            self.caret_col += encoded.len;
            self.notifyChange();
        }

        /// Backspace at caret: delete one scalar left (or join with previous line at col 0).
        fn deleteLeft(self: *Self) void {
            const row = self.caret_row;
            const col = self.caret_col;
            if (col == 0) {
                // Join with the previous line
                if (row == 0) return;
                const prev_row = row - 1;
                const prev_len = self.line_len[prev_row];
                const cur_len = self.line_len[row];
                // Only join if the combined length fits
                if (prev_len + cur_len > line_cap) return;
                // Append current line to previous
                @memcpy(self.lines[prev_row][prev_len..][0..cur_len], self.lines[row][0..cur_len]);
                self.line_len[prev_row] += cur_len;
                // Shift lines up
                var r = row;
                while (r + 1 < self.num_lines) : (r += 1) {
                    @memcpy(self.lines[r][0..line_cap], &self.lines[r + 1]);
                    self.line_len[r] = self.line_len[r + 1];
                }
                self.num_lines -= 1;
                self.caret_row = prev_row;
                self.caret_col = prev_len;
            } else {
                // Delete one scalar left within the line
                const new_col = prevScalar(&self.lines[row], col);
                const seq_len = col - new_col;
                const tail = self.line_len[row] - col;
                if (tail > 0)
                    @memmove(self.lines[row][new_col..][0..tail], self.lines[row][col..][0..tail]);
                self.line_len[row] -= seq_len;
                self.caret_col = new_col;
            }
            self.notifyChange();
        }

        /// Enter: split the current line at caret, inserting a new line below.
        fn splitLine(self: *Self) void {
            if (self.num_lines >= max_lines) return; // no room
            const row = self.caret_row;
            const col = self.caret_col;
            const cur_len = self.line_len[row];
            const tail_len = cur_len - col;
            // Shift lines down to make room
            var r = self.num_lines;
            while (r > row + 1) : (r -= 1) {
                @memcpy(self.lines[r][0..line_cap], &self.lines[r - 1]);
                self.line_len[r] = self.line_len[r - 1];
            }
            // New line = tail of current
            @memcpy(self.lines[row + 1][0..tail_len], self.lines[row][col..][0..tail_len]);
            self.line_len[row + 1] = tail_len;
            // Current line = head (up to col)
            self.line_len[row] = col;
            self.num_lines += 1;
            self.caret_row = row + 1;
            self.caret_col = 0;
            self.notifyChange();
        }

        /// Move caret left one scalar (or wrap to end of previous line). Returns false at doc start.
        fn caretLeft(self: *Self) bool {
            if (self.caret_col == 0) {
                if (self.caret_row == 0) return false;
                self.caret_row -= 1;
                self.caret_col = self.line_len[self.caret_row];
            } else {
                self.caret_col = prevScalar(&self.lines[self.caret_row], self.caret_col);
            }
            self.control.invalidate(.visual);
            return true;
        }

        /// Move caret right one scalar (or wrap to start of next line). Returns false at doc end.
        fn caretRight(self: *Self) bool {
            const row = self.caret_row;
            if (self.caret_col >= self.line_len[row]) {
                if (row + 1 >= self.num_lines) return false;
                self.caret_row += 1;
                self.caret_col = 0;
            } else {
                self.caret_col = nextScalar(&self.lines[row], self.caret_col, self.line_len[row]);
            }
            self.control.invalidate(.visual);
            return true;
        }

        /// Move caret up one row, clamping column to line end. Returns false if already on row 0.
        fn caretUp(self: *Self) bool {
            if (self.caret_row == 0) return false;
            self.caret_row -= 1;
            self.caret_col = clampCol(self, self.caret_row, self.caret_col);
            self.control.invalidate(.visual);
            return true;
        }

        /// Move caret down one row, clamping column to line end. Returns false if on last row.
        fn caretDown(self: *Self) bool {
            if (self.caret_row + 1 >= self.num_lines) return false;
            self.caret_row += 1;
            self.caret_col = clampCol(self, self.caret_row, self.caret_col);
            self.control.invalidate(.visual);
            return true;
        }

        /// Clamp a desired byte offset to a valid UTF-8 boundary in `row`, ≤ line_len.
        fn clampCol(self: *const Self, row: usize, desired: usize) usize {
            const len = self.line_len[row];
            if (desired >= len) return len;
            // Walk forward to find the largest boundary ≤ desired
            var pos: usize = 0;
            while (pos < desired) {
                const next = nextScalar(&self.lines[row], pos, len);
                if (next > desired) break;
                pos = next;
            }
            return pos;
        }

        fn notifyChange(self: *Self) void {
            self.control.invalidate(.visual);
            if (self.on_change) |h| h(&self.control, self.control.ctx);
            if (self.out_sig) |sig| {
                // Serialise all active lines into sig_buf, separated by '\n'. BUG mirroring cabi.zig's
                // BUG-1 (01M1T5HZV item 1, `prism_signal_str_set`): from the SECOND call on, `sig.value`
                // ALIASES `sig_buf` (the previous call pointed it there, and sig_buf's address never
                // moves), so `Signal.set`'s own `contentEql` would compare `sig_buf` against itself --
                // we've already overwritten it with the NEW content by the time `set` looks, so a
                // same-length edit that changes CONTENT always reads as "unchanged" and never notifies
                // (confirmed: `TextAreaTyped(3,8)` at capacity, appendLine dropping the oldest line
                // shifts every line but keeps the same total serialized length). Fix: detect a real
                // change by comparing each chunk against its OLD bytes -- still resident just ahead of
                // the write, since the source lines live in `self.lines[]`, never in `sig_buf` itself --
                // BEFORE overwriting them, then bypass Signal.set's now-unsound self-compare and notify
                // directly, exactly like BUG-1's fix.
                const old_len = self.sig_len;
                var pos: usize = 0;
                var changed = false;
                for (0..self.num_lines) |ri| {
                    const line = self.lineSlice(ri);
                    const room = self.sig_buf.len - pos;
                    const n = @min(line.len, room);
                    if (!changed and pos + n <= old_len and !std.mem.eql(u8, self.sig_buf[pos..][0..n], line[0..n])) changed = true;
                    @memcpy(self.sig_buf[pos..][0..n], line[0..n]);
                    pos += n;
                    if (ri + 1 < self.num_lines and pos < self.sig_buf.len) {
                        if (!changed and pos < old_len and self.sig_buf[pos] != '\n') changed = true;
                        self.sig_buf[pos] = '\n';
                        pos += 1;
                    }
                }
                if (pos != old_len) changed = true;
                self.sig_len = pos;
                // BUG-5 (01M1TAHM6C): `changed` only proves the serialized content differs from what
                // THIS control last wrote into `sig_buf` -- it says nothing about the signal's CURRENT
                // value, which an external writer (prism_signal_str_set) may have re-pointed elsewhere
                // entirely since. OR the real signal compare back in, mirroring TextInput's fix.
                if (changed or !std.mem.eql(u8, sig.get(), self.sig_buf[0..pos])) {
                    sig.replace(self.sig_buf[0..pos]);
                }
            }
        }

        // ── vtable ────────────────────────────────────────────────────────────────────────────────────

        fn onKeystroke(c: *Control, ks: Keystroke) bool {
            const self: *Self = @fieldParentPtr("control", c);
            return switch (ks) {
                .text => |cp| blk: {
                    if (!core.isTextScalar(cp)) break :blk false;
                    var enc: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(cp, &enc) catch break :blk false;
                    self.lineInsert(enc[0..n]);
                    break :blk true;
                },
                .chord => |ch| switch (ch.key) {
                    .backspace => blk: {
                        self.deleteLeft();
                        break :blk true;
                    },
                    .enter => blk: { // split line
                        self.splitLine();
                        break :blk true;
                    },
                    .arrow_up => self.caretUp(),
                    .arrow_down => self.caretDown(),
                    .arrow_left => self.caretLeft(),
                    .arrow_right => self.caretRight(),
                    .home => blk: {
                        self.caret_col = 0;
                        self.control.invalidate(.visual);
                        break :blk true;
                    },
                    .end => blk: {
                        self.caret_col = self.line_len[self.caret_row];
                        self.control.invalidate(.visual);
                        break :blk true;
                    },
                    .tab, .escape => false, // pass through to FocusRing
                    else => false,
                },
            };
        }

        fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
            const self: *const Self = @fieldParentPtr("control", c);
            if (avail.h == 0 or avail.w == 0) return .{ .w = 0, .h = 0 };
            // Width: widest line + 1 for caret; minimum 2
            var max_w: u16 = 0;
            for (0..self.num_lines) |r| {
                const lw = ctx.textWidth(self.lineSlice(r));
                if (lw > max_w) max_w = lw;
            }
            // Width: the widest line + the caret column, plus the field inset each side under pixel (paintFn
            // starts the text `bevel + pad` in).
            const w: u16 = @min(@max(max_w +| 1, 2) +| 2 *| ctx.fieldInset(), avail.w);
            // Height: one row per line, plus the field inset above and below under pixel (`nativeLinesH`).
            const h: u16 = @min(ctx.nativeLinesH(@intCast(@min(self.num_lines, std.math.maxInt(u16))), avail.h), avail.h);
            return .{ .w = w, .h = h };
        }

        fn renderFn(c: *const Control, s: *Surface) void {
            const self: *Self = @constCast(@fieldParentPtr("control", c)); // last_view_rows scratch write (the widgetFn precedent)
            const r = c.rect;
            if (r.w == 0 or r.h == 0) return;
            const end = r.x +| r.w;
            const base: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
            const focused = c.focused and s.host_focused;
            const col: Color = if (focused) s.theme.color(.accent) else base;
            const rows_avail: u16 = r.h;
            self.last_view_rows = rows_avail; // the PgUp/PgDn stride (pageUp/pageDown doc)
            // follow_tail (the LOG stance): window the render onto the LAST rows that fit — minus
            // any paged-up offset (clamped so the top-most window still shows the first line; a
            // stale over-large offset from lines evicted since the page-up self-heals here) — so
            // an appended line is always visible when pinned. Editor default: top-anchored, unchanged.
            const first: usize = if (self.follow_tail) self.firstVisible(rows_avail) else 0;
            for (first..self.num_lines) |ri| {
                const vis = ri - first;
                if (vis >= rows_avail) break;
                const y = r.y +| @as(u16, @intCast(vis));
                const line = self.lineSlice(ri);
                const x_after = render.drawText(s, r.x, y, end, line, col);
                // Draw caret on the active row when focused
                if (focused and ri == self.caret_row and x_after < end) {
                    _ = render.drawText(s, x_after, y, end, "|", s.theme.color(.accent));
                }
            }
        }

        /// Pixel-paint vtable body (rendering Projection 2 — the multi-line native EDIT). DEFINING feature:
        /// a SUNKEN frame around a recessed multi-line text region. Draws: a sunken bg fill, the
        /// `sunkenFrame` bevel, each active line of text (one pixel-line-height row apart), a `|` caret on
        /// the active row when focused, and a focus ring. No-op fallback when not engaged.
        fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
            const self: *Self = @constCast(@fieldParentPtr("control", c)); // last_view_rows scratch write (the widgetFn precedent)
            const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
            const painter = pc.painter;
            const m = pc.m;
            const r = pc.r;

            // 1) Sunken field fill (flat bg — recessed, not gradient-faced).
            const bg_rgba = painter.resolveColor(theme.color(.bg), true);
            painter.fillRect(r, bg_rgba);

            // 2) The SUNKEN frame (shadow top/left, lit bottom/right).
            const bevel = painter.bevelPairPx(theme, .raised);
            const light = bevel.light;
            const dark = bevel.dark; // calculated shadow
            painter.sunkenFrame(r, light, dark, m.bevel_width);

            // 3) Each active line, stacked by the pixel line height, inset by the bevel + pad. fg unfocused,
            //    accent focused. Caret `|` after the active row's text when focused.
            const base: Color = if (self.fg == .default) theme.color(.fg) else self.fg;
            const focused = c.focused and painter.ps.host_focused;
            const text_color: Color = if (focused) theme.color(.accent) else base;
            const text_rgba = painter.resolveColor(text_color, false);
            const caret_rgba = painter.resolveColor(theme.color(.accent), false);
            const pad = @as(u32, m.bevel_width) + @as(u32, m.control_pad);
            const lh = @as(u32, @max(1, painter.ps.metrics.line_height));
            const x0 = r.x +| pad;
            const inner_bottom = r.y +| r.h -| pad;
            // follow_tail (the LOG stance) — the PIXEL face's tail window, mirroring renderFn's:
            // this loop was top-anchored from line 0, so a log taller than the field never showed
            // its newest lines (found live on the Enix -w face — the cell-face fix alone didn't
            // cover the windowed-pixel present, and the win32 native EDIT masked it there).
            const inner_h = (r.h -| pad -| pad);
            const cap_lines: usize = @max(1, inner_h / lh);
            self.last_view_rows = cap_lines; // the PgUp/PgDn stride on this face
            const first: usize = if (self.follow_tail) self.firstVisible(cap_lines) else 0; // renderFn's own resolver — one anchor, both faces
            var ri: usize = first;
            while (ri < self.num_lines) : (ri += 1) {
                const ty = r.y +| pad +| @as(u32, @intCast(ri - first)) *| lh;
                if (ty +| lh > inner_bottom) break; // past the inner field
                const line = self.lineSlice(ri);
                painter.drawText(x0, ty, line, text_rgba, bg_rgba);
                if (focused and ri == self.caret_row) {
                    const text_w = @as(u32, painter.ps.metrics.textWidth(line));
                    painter.drawText(x0 +| text_w, ty, "|", caret_rgba, bg_rgba);
                }
            }

            // 4) Focus ring.
            if (focused) {
                const ring = painter.resolveColor(theme.color(.accent), false);
                painter.focusRing(r, ring, m.focus_ring_inset);
            }
        }
    };
}

/// Default TextArea: 16 lines × 128 bytes per line.
pub const TextArea = TextAreaTyped(16, 128);

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "TextArea: accepts_text comes with text_caret, on the active row after the text before the caret" {
    var ta = TextAreaTyped(4, 8).init();
    try Control.expectTextCaret(&ta.control);
    try testing.expect(ta.control.accepts_text);
    ta.appendLine("ab");
    ta.appendLine("cde");
    ta.caret_row = 1;
    ta.caret_col = 2;
    ta.control.rect = .{ .x = 3, .y = 5, .w = 10, .h = 4 };
    ta.control.last_ctx = core.layout.cell;
    const r = ta.control.vtable.text_caret.?(&ta.control);
    try testing.expectEqual(@as(u16, 5), r.x); // 3 + "cd"
    try testing.expectEqual(@as(u16, 6), r.y); // row 1
}

test "TextArea: appendLine fills the fresh line, grows, then drops the oldest at capacity" {
    var ta = TextAreaTyped(3, 8).init();
    ta.appendLine("a"); // fills the initial empty line — no phantom blank row above the first entry
    ta.appendLine("b");
    ta.appendLine("c");
    try testing.expectEqual(@as(usize, 3), ta.num_lines);
    try testing.expectEqualStrings("a", ta.lineSlice(0));
    try testing.expectEqualStrings("c", ta.lineSlice(2));
    ta.appendLine("d"); // at capacity: "a" drops, everything shifts up
    try testing.expectEqual(@as(usize, 3), ta.num_lines);
    try testing.expectEqualStrings("b", ta.lineSlice(0));
    try testing.expectEqualStrings("d", ta.lineSlice(2));
    // truncation at line_cap, not overflow
    ta.appendLine("0123456789");
    try testing.expectEqualStrings("01234567", ta.lineSlice(2));
}

var set_text_changes: u32 = 0;
fn countSetTextChange(_: *Control, _: ?*anyopaque) void {
    set_text_changes += 1;
}

test "TextArea: setText keeps leading empty lines, resets the sequence, and notifies once" {
    var ta = TextAreaTyped(4, 8).init();
    ta.on_change = countSetTextChange;
    ta.appendLine("old");
    ta.appendLine("older");
    ta.wheel_acc.rem = 3;
    ta.last_view_rows = 2;
    ta.anchor_seq = 1;
    set_text_changes = 0;
    try ta.setText("\nb");
    try testing.expectEqual(@as(u32, 1), set_text_changes); // one notify, not one per line
    try testing.expectEqual(@as(usize, 2), ta.num_lines);
    try testing.expectEqualStrings("", ta.lineSlice(0)); // the leading empty line survives
    try testing.expectEqualStrings("b", ta.lineSlice(1));
    try testing.expectEqual(@as(u64, 0), ta.oldestSeq());
    try testing.expectEqual(@as(?u64, null), ta.anchor_seq);
    try testing.expectEqual(@as(usize, 0), ta.last_view_rows);
    try testing.expectEqual(@as(usize, 1), ta.caret_row);
    try testing.expectEqual(@as(usize, 1), ta.caret_col);

    try ta.setText("\n");
    try testing.expectEqual(@as(usize, 2), ta.num_lines);
    try testing.expectEqual(@as(u64, 0), ta.oldestSeq());
    try ta.setText("\n\nx");
    try testing.expectEqual(@as(usize, 3), ta.num_lines);
    try testing.expectEqualStrings("x", ta.lineSlice(2));
    try testing.expectEqual(@as(u64, 0), ta.oldestSeq());
}

test "TextArea: setText refuses an over-long line or too many lines and leaves the document alone" {
    var ta = TextAreaTyped(2, 4).init();
    try ta.setText("ab\ncd");
    try testing.expectError(error.TooLong, ta.setText("abcde"));
    try testing.expectError(error.TooManyLines, ta.setText("a\nb\nc"));
    try testing.expectEqual(@as(usize, 2), ta.num_lines);
    try testing.expectEqualStrings("ab", ta.lineSlice(0));
    try testing.expectEqualStrings("cd", ta.lineSlice(1));
}

test "TextArea: follow_tail windows the cell render onto the LAST rows that fit" {
    var ta = TextAreaTyped(8, 8).init();
    ta.follow_tail = true;
    for ([_][]const u8{ "l0", "l1", "l2", "l3", "l4" }) |l| ta.appendLine(l);
    var s = try Surface.init(testing.allocator, 4, 3);
    defer s.deinit(testing.allocator);
    ta.control.rect = .{ .x = 0, .y = 0, .w = 4, .h = 3 }; // 3 visible rows, 5 lines ⇒ show l2..l4
    ta.control.render(&s);
    try testing.expectEqualStrings("2", s.at(1, 0).glyph()); // top visible row = l2, NOT l0
    try testing.expectEqualStrings("3", s.at(1, 1).glyph());
    try testing.expectEqualStrings("4", s.at(1, 2).glyph());
    // editor default (follow_tail off) stays top-anchored — the pre-existing behavior
    ta.follow_tail = false;
    var s2 = try Surface.init(testing.allocator, 4, 3);
    defer s2.deinit(testing.allocator);
    ta.control.render(&s2);
    try testing.expectEqualStrings("0", s2.at(1, 0).glyph());
}

test "TextArea: PgUp/PgDn page the follow_tail window; bottoming out re-pins; the editor face is untouched (both directions)" {
    var ta = TextAreaTyped(8, 8).init();
    ta.follow_tail = true;
    for ([_][]const u8{ "l0", "l1", "l2", "l3", "l4", "l5", "l6" }) |l| ta.appendLine(l);
    var s = try Surface.init(testing.allocator, 4, 3);
    defer s.deinit(testing.allocator);
    ta.control.rect = .{ .x = 0, .y = 0, .w = 4, .h = 3 };
    ta.control.render(&s); // pinned: l4..l6 — and primes last_view_rows (the PgUp stride) = 3
    try testing.expectEqualStrings("4", s.at(1, 0).glyph());
    ta.pageUp(); // one viewport up: l1..l3
    ta.control.render(&s);
    try testing.expectEqualStrings("1", s.at(1, 0).glyph());
    try testing.expectEqualStrings("3", s.at(1, 2).glyph());
    ta.pageUp(); // clamped at the top: l0..l2 (never above the first line)
    ta.control.render(&s);
    try testing.expectEqualStrings("0", s.at(1, 0).glyph());
    ta.pageUp(); // already at the top: stays
    ta.control.render(&s);
    try testing.expectEqualStrings("0", s.at(1, 0).glyph());
    ta.pageDown();
    ta.pageDown(); // back past the tail: RE-PINS (anchor back to null)…
    try testing.expectEqual(@as(?u64, null), ta.anchor_seq);
    ta.appendLine("l7"); // …so a new arrival is visible again (the follow_tail contract resumes)
    ta.control.render(&s);
    try testing.expectEqualStrings("7", s.at(1, 2).glyph());
    // POSITIVE direction — paging is a follow_tail (log) behavior only: the editor face ignores
    // a stray offset and stays top-anchored (l0..l7 stored, cap 8 — nothing evicted).
    ta.follow_tail = false;
    ta.anchor_seq = 2;
    ta.control.render(&s);
    try testing.expectEqualStrings("0", s.at(1, 0).glyph()); // top-anchored: the first stored line
}

test "TextArea: a paged-up window is eviction-stable — appendLine at capacity keeps a valid window (offset clamps, no underflow)" {
    var ta = TextAreaTyped(4, 8).init();
    ta.follow_tail = true;
    for ([_][]const u8{ "a", "b", "c", "d" }) |l| ta.appendLine(l); // at cap
    var s = try Surface.init(testing.allocator, 4, 2);
    defer s.deinit(testing.allocator);
    ta.control.rect = .{ .x = 0, .y = 0, .w = 4, .h = 2 };
    ta.control.render(&s); // pinned: c,d; stride = 2
    ta.pageUp(); // window a,b (offset 2 = the max)
    ta.control.render(&s);
    try testing.expectEqualStrings("a", s.at(0, 0).glyph());
    // Eviction under a paged-up reader: "a" drops, everything shifts. The reader was anchored to
    // the line that just died, so `firstVisible` CLAMPS to the oldest line still held rather than
    // dangling or underflowing — the view holds as close to where it was as the ring allows.
    ta.appendLine("e");
    ta.control.render(&s);
    try testing.expectEqualStrings("b", s.at(0, 0).glyph());
    try testing.expectEqualStrings("c", s.at(0, 1).glyph());
}

test "TextArea: a paged-up view STAYS PUT under arrivals — the anchored line does not move (01M00N960)" {
    // THE RULING (Scott, 2026-08-25): when the reader has paged up, an arriving line must not move
    // what they are looking at. This is the positive that the offset-from-tail v1 could not satisfy:
    // under it every append slid the window by exactly one line, so the FIRST VISIBLE line changed
    // on every arrival. Revert-proof: restore the tail-relative `first` math and this goes red on
    // the very first append (l1 where l0 is asserted).
    var ta = TextAreaTyped(32, 8).init();
    ta.follow_tail = true;
    for ([_][]const u8{ "l0", "l1", "l2", "l3", "l4", "l5" }) |l| ta.appendLine(l);
    var s = try Surface.init(testing.allocator, 4, 3);
    defer s.deinit(testing.allocator);
    ta.control.rect = .{ .x = 0, .y = 0, .w = 4, .h = 3 };
    ta.control.render(&s); // pinned at the tail: l3..l5, stride = 3
    ta.pageUp(); // paged up: l0..l2
    ta.control.render(&s);
    try testing.expectEqualStrings("0", s.at(1, 0).glyph());
    // Four arrivals, well short of evicting the anchored line (cap 32): the top of the view must
    // still be l0 after EVERY one of them.
    for ([_][]const u8{ "l6", "l7", "l8", "l9" }) |l| {
        ta.appendLine(l);
        ta.control.render(&s);
        try testing.expectEqualStrings("0", s.at(1, 0).glyph()); // stayed put
        try testing.expectEqualStrings("2", s.at(1, 2).glyph()); // …and so did the bottom
    }
    // PgDn back to the tail re-pins, and THEN arrivals are visible again (the follow_tail contract
    // is not lost — the paired negative, so "stays put" can't be satisfied by simply never moving).
    while (ta.anchor_seq != null) ta.pageDown();
    ta.appendLine("lA");
    ta.control.render(&s);
    try testing.expectEqualStrings("A", s.at(1, 2).glyph());
}

test "TextArea: the cell and pixel faces resolve the SAME first visible line (one anchor, two projections)" {
    // 01M00N960: the two software faces each had their own copy of the window math, so an anchor
    // change had to land in both or they would disagree about what "paged up" means — a divergence
    // no test covered. They now share `firstVisible`; this pins that they agree across pinned,
    // paged-up, and clamped-at-top states.
    var ta = TextAreaTyped(16, 8).init();
    ta.follow_tail = true;
    for ([_][]const u8{ "a", "b", "c", "d", "e", "f" }) |l| ta.appendLine(l);
    try testing.expectEqual(@as(usize, 3), ta.firstVisible(3)); // pinned: last 3 of 6
    ta.anchor_seq = 1; // anchored on "b"
    try testing.expectEqual(@as(usize, 1), ta.firstVisible(3));
    ta.anchor_seq = 0;
    try testing.expectEqual(@as(usize, 0), ta.firstVisible(3)); // the top
    ta.anchor_seq = 99; // past the end: clamped to the tail window, never off the end
    try testing.expectEqual(@as(usize, 3), ta.firstVisible(3));
    ta.anchor_seq = null;
    try testing.expectEqual(@as(usize, 0), ta.firstVisible(99)); // viewport taller than the log
}

// A LARGE instantiation in caller-owned static storage — commlink's chat-log geometry
// (`TextAreaTyped(200, 256)`, ~155 KiB), the one `init`'s by-value shape could not fit on a 256 KiB
// ring-3 stack. Static, not a test local, so the test exercises the real usage: storage that already
// exists, initialised through a pointer.
const BigLog = TextAreaTyped(200, 256);
var big_log: BigLog = undefined;

test "TextArea: initInPlace initialises caller-owned storage to exactly init()'s state, at any size" {
    // NEGATIVE ARM — the storage is genuinely uninitialised before the call (poisoned to a state
    // init() can never produce), so a no-op initInPlace would leave these assertions failing.
    big_log.num_lines = 0xDEAD;
    big_log.caret_row = 0xBEEF;
    big_log.next_seq = 0xF00D;
    big_log.control.role = .list;

    big_log.initInPlace();

    // POSITIVE ARM — field-for-field the same state the by-value init produces on the stock size.
    const stock = TextArea.init();
    try testing.expectEqual(stock.num_lines, big_log.num_lines);
    try testing.expectEqual(stock.caret_row, big_log.caret_row);
    try testing.expectEqual(stock.caret_col, big_log.caret_col);
    try testing.expectEqual(stock.next_seq, big_log.next_seq);
    try testing.expectEqual(stock.anchor_seq, big_log.anchor_seq);
    try testing.expectEqual(stock.follow_tail, big_log.follow_tail);
    try testing.expectEqual(stock.read_only, big_log.read_only);
    try testing.expectEqual(stock.control.role, big_log.control.role);
    try testing.expectEqualStrings("", big_log.lineSlice(0));

    // …and it is a working control afterwards, not merely a zeroed one.
    big_log.appendLine("hello");
    try testing.expectEqualStrings("hello", big_log.lineSlice(0));
}

test "TextArea: init has one empty line, caret at (0,0)" {
    const ta = TextArea.init();
    try testing.expectEqual(@as(usize, 1), ta.num_lines);
    try testing.expectEqual(@as(usize, 0), ta.caret_row);
    try testing.expectEqual(@as(usize, 0), ta.caret_col);
    try testing.expectEqualStrings("", ta.lineSlice(0));
}

test "TextArea: printable char inserts into first line" {
    var ta = TextArea.init();
    _ = ta.control.keystroke(Keystroke.char('A'));
    _ = ta.control.keystroke(Keystroke.char('B'));
    _ = ta.control.keystroke(Keystroke.char('C'));
    try testing.expectEqualStrings("ABC", ta.lineSlice(0));
    try testing.expectEqual(@as(usize, 3), ta.caret_col);
}

test "TextArea: Enter splits the line at caret" {
    var ta = TextArea.init();
    _ = ta.control.keystroke(Keystroke.char('A'));
    _ = ta.control.keystroke(Keystroke.char('B'));
    _ = ta.control.keystroke(Keystroke.key(.arrow_left)); // Left: caret_col = 1
    _ = ta.control.keystroke(Keystroke.key(.enter)); // split: line 0 = "A", line 1 = "B"
    try testing.expectEqual(@as(usize, 2), ta.num_lines);
    try testing.expectEqualStrings("A", ta.lineSlice(0));
    try testing.expectEqualStrings("B", ta.lineSlice(1));
    try testing.expectEqual(@as(usize, 1), ta.caret_row);
    try testing.expectEqual(@as(usize, 0), ta.caret_col);
}

test "TextArea: Backspace joins lines at col 0" {
    var ta = TextArea.init();
    _ = ta.control.keystroke(Keystroke.char('A'));
    _ = ta.control.keystroke(Keystroke.key(.enter)); // split → 2 lines
    try testing.expectEqual(@as(usize, 2), ta.num_lines);
    _ = ta.control.keystroke(Keystroke.key(.backspace)); // Backspace at row 1 col 0 → join
    try testing.expectEqual(@as(usize, 1), ta.num_lines);
    try testing.expectEqualStrings("A", ta.lineSlice(0));
    try testing.expectEqual(@as(usize, 0), ta.caret_row);
    try testing.expectEqual(@as(usize, 1), ta.caret_col);
}

test "TextArea: Backspace deletes char within a line" {
    var ta = TextArea.init();
    _ = ta.control.keystroke(Keystroke.char('A'));
    _ = ta.control.keystroke(Keystroke.char('B'));
    _ = ta.control.keystroke(Keystroke.key(.backspace));
    try testing.expectEqualStrings("A", ta.lineSlice(0));
    try testing.expectEqual(@as(usize, 1), ta.caret_col);
}

test "TextArea: Left/Right navigate within a line" {
    var ta = TextArea.init();
    _ = ta.control.keystroke(Keystroke.char('X'));
    _ = ta.control.keystroke(Keystroke.char('Y'));
    try testing.expect(ta.control.keystroke(Keystroke.key(.arrow_left))); // Left → col 1
    try testing.expectEqual(@as(usize, 1), ta.caret_col);
    try testing.expect(ta.control.keystroke(Keystroke.key(.arrow_right))); // Right → col 2
    try testing.expectEqual(@as(usize, 2), ta.caret_col);
}

test "TextArea: Left at document start returns false (not consumed)" {
    var ta = TextArea.init();
    try testing.expect(!ta.control.keystroke(Keystroke.key(.arrow_left)));
}

test "TextArea: Right at document end returns false (not consumed)" {
    var ta = TextArea.init();
    _ = ta.control.keystroke(Keystroke.char('Z'));
    try testing.expect(!ta.control.keystroke(Keystroke.key(.arrow_right)));
}

test "TextArea: Up/Down navigate rows with column clamping" {
    var ta = TextArea.init();
    _ = ta.control.keystroke(Keystroke.char('A'));
    _ = ta.control.keystroke(Keystroke.char('B'));
    _ = ta.control.keystroke(Keystroke.char('C'));
    _ = ta.control.keystroke(Keystroke.key(.enter)); // line 0: "ABC", line 1: ""
    // caret is at row 1, col 0; go up
    try testing.expect(ta.control.keystroke(Keystroke.key(.arrow_up))); // Up → row 0
    try testing.expectEqual(@as(usize, 0), ta.caret_row);
    try testing.expectEqual(@as(usize, 0), ta.caret_col); // desired 0, valid in "ABC"
    // Move to End of line 0 then Down
    _ = ta.control.keystroke(Keystroke.key(.end)); // End → col 3
    try testing.expect(ta.control.keystroke(Keystroke.key(.arrow_down))); // Down → row 1
    try testing.expectEqual(@as(usize, 1), ta.caret_row);
    try testing.expectEqual(@as(usize, 0), ta.caret_col); // line 1 empty, clamped to 0
}

test "TextArea: Up at top returns false, Down at bottom returns false" {
    var ta = TextArea.init();
    try testing.expect(!ta.control.keystroke(Keystroke.key(.arrow_up))); // Up at row 0
    try testing.expect(!ta.control.keystroke(Keystroke.key(.arrow_down))); // Down (1 line)
}

test "TextArea: Home/End jump to line bounds" {
    var ta = TextArea.init();
    _ = ta.control.keystroke(Keystroke.char('A'));
    _ = ta.control.keystroke(Keystroke.char('B'));
    _ = ta.control.keystroke(Keystroke.key(.home)); // Home → col 0
    try testing.expectEqual(@as(usize, 0), ta.caret_col);
    _ = ta.control.keystroke(Keystroke.key(.end)); // End → col 2
    try testing.expectEqual(@as(usize, 2), ta.caret_col);
}

test "TextArea: Tab and Escape are not consumed" {
    var ta = TextArea.init();
    try testing.expect(!ta.control.keystroke(Keystroke.key(.tab)));
    try testing.expect(!ta.control.keystroke(Keystroke.key(.escape)));
}

test "TextArea: on_change fires on insert, delete, and split" {
    var change_count: u32 = 0;
    const onChange = struct {
        fn f(c: *Control, ctx: ?*anyopaque) void {
            _ = c;
            const cnt: *u32 = @ptrCast(@alignCast(ctx.?));
            cnt.* += 1;
        }
    }.f;
    var ta = TextArea.init();
    ta.control.ctx = &change_count;
    ta.on_change = onChange;
    _ = ta.control.keystroke(Keystroke.char('X'));
    try testing.expectEqual(@as(u32, 1), change_count);
    _ = ta.control.keystroke(Keystroke.key(.enter));
    try testing.expectEqual(@as(u32, 2), change_count);
    _ = ta.control.keystroke(Keystroke.key(.backspace));
    try testing.expectEqual(@as(u32, 3), change_count);
}

test "TextArea: measures height = num_lines, width = widest line + 1 caret" {
    var ta = TextArea.init();
    _ = ta.control.keystroke(Keystroke.char('A'));
    _ = ta.control.keystroke(Keystroke.char('B'));
    _ = ta.control.keystroke(Keystroke.key(.enter));
    _ = ta.control.keystroke(Keystroke.char('C'));
    // 2 lines: "AB" (len 2), "C" (len 1)
    const d = ta.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 2), d.h);
    try testing.expectEqual(@as(u16, 3), d.w); // widest "AB" = 2 cols + 1 caret
}

test "TextArea: renders all lines; caret on active row when focused" {
    const saved = core.glyphs.mode;
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = saved;

    var ta = TextArea.init();
    _ = ta.control.keystroke(Keystroke.char('H'));
    _ = ta.control.keystroke(Keystroke.char('i'));
    _ = ta.control.keystroke(Keystroke.key(.enter));
    _ = ta.control.keystroke(Keystroke.char('J'));
    // Two lines: "Hi" (row 0), "J" (row 1); caret at row 1, col 1
    _ = ta.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    ta.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    ta.control.focused = true;
    ta.control.render(&s);
    // Row 0: "Hi" (no caret — not the active row)
    try testing.expectEqualStrings("H", s.at(0, 0).glyph());
    try testing.expectEqualStrings("i", s.at(1, 0).glyph());
    // Row 1: "J" then caret "|"
    try testing.expectEqualStrings("J", s.at(0, 1).glyph());
    try testing.expectEqualStrings("|", s.at(1, 1).glyph());
}

test "TextArea: role = .field, focusable, maps to WidgetKind.textarea (win32 P3)" {
    const ta = TextArea.init();
    try testing.expectEqual(core.Role.field, ta.control.role);
    try testing.expect(ta.control.takesKeys());
    try testing.expect(ta.control.vtable.widget != null);
}

// ── win32 P3: WidgetKind.textarea mapping (01KXK2Q77) ───────────────────────────────────────────────

test "TextArea: maps to WidgetKind.textarea" {
    var ta = TextArea.init();
    _ = ta.control.keystroke(Keystroke.char('X'));
    const wgt = ta.control.vtable.widget.?(&ta.control);
    try testing.expectEqual(core.WidgetKind.textarea, wgt.kind);
}

test "TextArea: widget() CRLF-joins active lines (the win32 multiline EDIT convention)" {
    var ta = TextArea.init();
    _ = ta.control.keystroke(Keystroke.char('A'));
    _ = ta.control.keystroke(Keystroke.char('B'));
    _ = ta.control.keystroke(Keystroke.key(.enter)); // split: line 0 = "AB", line 1 = ""
    _ = ta.control.keystroke(Keystroke.char('C'));
    const wgt = ta.control.vtable.widget.?(&ta.control);
    try testing.expectEqualStrings("AB\r\nC", wgt.text);
}

test "TextArea: widget() on a single-line buffer carries just that line (no trailing CRLF)" {
    var ta = TextArea.init();
    _ = ta.control.keystroke(Keystroke.char('Z'));
    const wgt = ta.control.vtable.widget.?(&ta.control);
    try testing.expectEqualStrings("Z", wgt.text);
}

// ── out_sig ──────────────────────────────────────────────────────────────────────────────────────

test "TextArea: out_sig fires on single-line insert with current content" {
    var sig = Signal([]const u8).init("");
    var ta = TextArea.init();
    ta.bindOutput(&sig);
    _ = ta.control.keystroke(Keystroke.char('A'));
    _ = ta.control.keystroke(Keystroke.char('B'));
    try testing.expectEqualStrings("AB", sig.get());
    _ = ta.control.keystroke(Keystroke.key(.backspace)); // Backspace: "A"
    try testing.expectEqualStrings("A", sig.get());
}

test "TextArea: out_sig carries multi-line content joined by newline" {
    var sig = Signal([]const u8).init("");
    var ta = TextArea.init();
    ta.bindOutput(&sig);
    _ = ta.control.keystroke(Keystroke.char('X'));
    _ = ta.control.keystroke(Keystroke.key(.enter)); // split: line 0 = "X", line 1 = ""
    // After the split, signal should be "X\n" (two lines: "X" + "").
    try testing.expectEqualStrings("X\n", sig.get());
    _ = ta.control.keystroke(Keystroke.char('Y')); // line 1 = "Y" → signal = "X\nY"
    try testing.expectEqualStrings("X\nY", sig.get());
}

test "TextArea: BUG-5 -- an external signal write is reconciled even when the shadow reads unchanged" {
    // Mirrors TextInput's BUG-5 fix: the length/chunk-vs-sig_buf compare only proves the serialized
    // content differs from what THIS control last PUSHED -- it says nothing about the signal's CURRENT
    // value, which an external writer (prism_signal_str_set) may have moved elsewhere entirely (sig_len/
    // sig_buf are never touched by anything outside TextArea itself). notifyChange is private, so this
    // reaches it directly (same file) to engineer the exact "same length, same bytes as last push"
    // collision without depending on which onKeystroke path produces it.
    // Revert-check: with only the length/chunk compare, the second push below is skipped and
    // `sig.get()` stays "zzz" forever.
    var sig = Signal([]const u8).init("");
    var ta = TextArea.init();
    ta.bindOutput(&sig);
    ta.lines[0][0] = 'A';
    ta.lines[0][1] = 'B';
    ta.line_len[0] = 2;
    ta.notifyChange();
    try testing.expectEqualStrings("AB", sig.get());

    sig.value = "zzz"; // external writer moves the signal without going through TextArea at all

    // Same total length (2) as `old_len`, same bytes as `sig_buf` already holds from the first push.
    ta.lines[0][0] = 'A';
    ta.lines[0][1] = 'B';
    ta.line_len[0] = 2;
    ta.notifyChange();
    try testing.expectEqualStrings("AB", sig.get()); // must catch up, not stay "zzz"
}

test "TextArea: out_sig not set → no crash on edit" {
    var ta = TextArea.init(); // out_sig = null
    _ = ta.control.keystroke(Keystroke.char('Z')); // must not panic
    try testing.expectEqualStrings("Z", ta.lineSlice(0));
}

test "TextArea: out_sig notifies on a SAME-LENGTH edit that changes content" {
    // appendLine's drop-oldest-at-capacity shifts every line but keeps the SAME total serialized
    // length when every line is the same width -- exactly the "same length, different content" shape
    // that a `sig.value`/`sig_buf` aliasing bug would silently swallow. Revert-proof: without the fix,
    // `sig.get()` still reads the STALE "aa\nbb\ncc" after the second appendLine call.
    var sig = Signal([]const u8).init("");
    var ta = TextAreaTyped(3, 8).init();
    ta.bindOutput(&sig);
    ta.appendLine("aa");
    ta.appendLine("bb");
    ta.appendLine("cc");
    try testing.expectEqualStrings("aa\nbb\ncc", sig.get());
    ta.appendLine("dd"); // drops "aa": same total length (8), different content
    try testing.expectEqualStrings("bb\ncc\ndd", sig.get());
}

// ── S5: native pixel paint — TextArea (the multi-line USER32 EDIT: sunken frame + lines) ───────────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .green,
    .bevel_light = .cyan,
    .bevel_dark = .red,
    .pixel = .{},
};

fn rgbaOf(c: Color) Rgba {
    return palette[paletteIndex(c, false)];
}

test "TextArea native paint: a SUNKEN frame — shadow top/left, lit bottom/right" {
    var ps = try PixelSurface.init(testing.allocator, 64, 48);
    defer ps.deinit(testing.allocator);
    var ta = TextArea.init();
    _ = ta.control.keystroke(Keystroke.char('A'));
    ta.control.native_paint = true;
    ta.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 48 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 48 });
    ta.control.paint(&painter, ta.control.rect, &native_test_theme);

    const light = rgbaOf(.cyan); // bevel_light (the LIT edge)
    const shadow = pixel_surface.shade(light, pixel_surface.bevel_shadow_pct);
    try testing.expectEqual(shadow, ps.get(0, 0)); // top-left → calculated shadow (sunken)
    try testing.expectEqual(light, ps.get(63, 47)); // bottom-right → lit
}

test "TextArea native paint: follow_tail windows onto the tail when lines exceed the field" {
    // 10 lines cannot fit a 48px field minus bevel+pad chrome at any line_height ≥ 8, so the tail
    // window must engage — asserted as PAINT DIVERGENCE between the two stances on identical
    // content (identical output = the window silently didn't engage, the exact shipped bug: the
    // CELL face windowed while this pixel face stayed top-anchored, and only the cell face had a
    // test — the Enix -w log then never scrolled live).
    var ta = TextArea.init();
    ta.control.native_paint = true;
    ta.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 48 };
    for ([_][]const u8{ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j" }) |l| ta.appendLine(l);

    var ps_top = try PixelSurface.init(testing.allocator, 64, 48);
    defer ps_top.deinit(testing.allocator);
    var p1 = PixelPainter.init(&ps_top, .{ .x = 0, .y = 0, .w = 64, .h = 48 });
    ta.follow_tail = false;
    ta.control.paint(&p1, ta.control.rect, &native_test_theme);

    var ps_tail = try PixelSurface.init(testing.allocator, 64, 48);
    defer ps_tail.deinit(testing.allocator);
    var p2 = PixelPainter.init(&ps_tail, .{ .x = 0, .y = 0, .w = 64, .h = 48 });
    ta.follow_tail = true;
    ta.control.paint(&p2, ta.control.rect, &native_test_theme);

    var differs = false;
    var y: u32 = 0;
    outer: while (y < 48) : (y += 1) {
        var x: u32 = 0;
        while (x < 64) : (x += 1) {
            if (!std.meta.eql(ps_top.get(x, y), ps_tail.get(x, y))) {
                differs = true;
                break :outer;
            }
        }
    }
    try testing.expect(differs);
}

test "TextArea native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var ps = try PixelSurface.init(testing.allocator, 64, 48);
    defer ps.deinit(testing.allocator);
    var ta = TextArea.init();
    ta.control.native_paint = true;
    ta.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 48 };
    const cell_only = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .white,
        .bevel_dark = .black,
    };
    try testing.expect(!ta.control.paintEngages(&cell_only));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 48 });
    ta.control.paint(&painter, ta.control.rect, &cell_only);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "TextArea native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    const saved = core.glyphs.mode;
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = saved;
    var ta = TextArea.init(); // native_paint = false (default)
    _ = ta.control.keystroke(Keystroke.char('H'));
    _ = ta.control.keystroke(Keystroke.char('i'));
    _ = ta.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    ta.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    ta.control.render(&s);
    try testing.expectEqualStrings("H", s.at(0, 0).glyph());
    try testing.expectEqualStrings("i", s.at(1, 0).glyph());
}

test "TextArea wheel: a log pages by lines through the anchor, re-pins at the tail, declines at the ends; the editor face declines" {
    var ta = TextAreaTyped(16, 8).init();
    ta.follow_tail = true;
    var names: [10][2]u8 = undefined;
    for (&names, 0..) |*n, i| {
        n.* = .{ 'l', '0' + @as(u8, @intCast(i)) };
        ta.appendLine(n);
    }
    var s = try Surface.init(testing.allocator, 4, 3);
    defer s.deinit(testing.allocator);
    ta.control.rect = .{ .x = 0, .y = 0, .w = 4, .h = 3 };
    ta.control.render(&s); // pinned: l7..l9; primes the viewport height (3)
    const wheel = ta.control.on_wheel.?;
    try testing.expect(!wheel(&ta.control, .{ .dy = 360 })); // at the tail: nothing later to show
    try testing.expectEqual(@as(?u64, null), ta.anchor_seq);
    try testing.expect(wheel(&ta.control, .{ .dy = -360 })); // one detent up: three lines, l4..l6
    ta.control.render(&s);
    try testing.expectEqualStrings("4", s.at(1, 0).glyph());
    try testing.expect(ta.anchor_seq != null);
    try testing.expect(wheel(&ta.control, .{ .dy = 120 })); // one line down
    ta.control.render(&s);
    try testing.expectEqualStrings("5", s.at(1, 0).glyph());
    ta.appendLine("l10"); // an arrival does not move a paged-up reader
    ta.control.render(&s);
    try testing.expectEqualStrings("5", s.at(1, 0).glyph());
    try testing.expect(wheel(&ta.control, .{ .dy = 1200 })); // to the tail: re-pinned
    try testing.expectEqual(@as(?u64, null), ta.anchor_seq);
    try testing.expect(wheel(&ta.control, .{ .dy = -12000 })); // to the first line
    ta.control.render(&s);
    try testing.expectEqualStrings("0", s.at(1, 0).glyph());
    try testing.expect(!wheel(&ta.control, .{ .dy = -120 }));
    // The editor face has no viewport scrolling.
    ta.follow_tail = false;
    try testing.expect(!wheel(&ta.control, .{ .dy = 360 }));
}

test "TextArea: a Private Use scalar is text" {
    var ta = TextArea.init();
    try testing.expect(ta.control.on_keystroke != null);
    try testing.expect(ta.control.keystroke(Keystroke.char(0xF004)));
    try testing.expectEqualStrings("\u{F004}", ta.lineSlice(0));
}

test "TextArea native: the measured height is nativeLinesH, so all 3 lines paint inside the rect (01M970B8R)" {
    var ta = TextArea.init();
    try ta.setText("one\ntwo\nthree");
    ta.control.native_paint = true;
    const pm = core.PixelMetrics{};
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    const d = ta.control.measure(.{ .w = 200, .h = 200 }, ctx);
    try testing.expectEqual(ctx.nativeLinesH(3, 200), d.h);
    try testing.expect(d.w >= ctx.textWidth("three") + 2 * ctx.fieldInset());
    ta.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    var ps = try PixelSurface.init(testing.allocator, 200, 100);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 100 });
    ta.control.paint(&painter, ta.control.rect, &native_test_theme);
    try testing.expectEqual(@as(usize, 3), ta.last_view_rows); // every line fits the inner field
    // The cell look keeps one row per line.
    try testing.expectEqual(@as(u16, 3), ta.control.measure(.{ .w = 40, .h = 40 }, core.layout.cell).h);
}
