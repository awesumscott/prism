//! `menu` — a backend-NEUTRAL menu model: a tree of `MenuItem`s (a menu bar's top entries, each with a
//! nested submenu of items, each of which may itself nest). Like the message box, a menu is NOT a retained
//! `Control` in the layout tree — it's a *command structure* a backend projects into its native menu
//! (win32 → an `HMENU` bar via `CreateMenu`/`AppendMenuW`/`SetMenu`; a future cell backend → a drawn
//! menu-bar strip + drop-down; GTK → a `GMenuModel`). The neutral shape is the tree + mnemonics; the
//! backend assigns command ids + routes activation back to the item's `action`.
//!
//! Mnemonics use the universal `&` convention (`&File` ⇒ display "File", Alt-F opens it; `&&` ⇒ a literal
//! `&`). `parseMnemonic` splits a raw label into its display text + the mnemonic char, so a cell backend
//! can underline the char and a win32 backend can pass the raw `&`-bearing label straight through (USER32
//! understands `&` natively) while still exposing the parsed char to the semantic face.

const std = @import("std");

/// A neutral menu item. A leaf carries an `action` (invoked when chosen); a branch carries `children` (a
/// submenu) and no action. A `separator` is a non-selectable divider rule (no label, no action). The
/// `label` is the RAW label including any `&` mnemonic marker — `parseMnemonic` derives the display text
/// and the accelerator char from it (so the model stays the single source; backends parse as needed).
pub const MenuItem = struct {
    /// Raw label, mnemonic `&` included (e.g. "&File", "E&xit"). Empty for a separator.
    label: []const u8 = "",
    /// Submenu (a branch). Empty ⇒ this is a leaf (or separator). Caller-owned, must outlive the model.
    children: []const MenuItem = &.{},
    /// Invoked when the item is chosen. null for branches + separators. The backend re-checks any cap on
    /// the way in (the neutral model is cap-agnostic; the binding to a cap-checked `Action` lives where a
    /// menu is wired to a View — mirrors how `Control.actions` are invoked).
    action: ?*const fn (ctx: ?*anyopaque) void = null,
    /// An opaque owner pointer handed to `action` (the owning View / window), like `Control.ctx`.
    ctx: ?*anyopaque = null,
    /// A separator rule: a non-selectable divider. When true, `label`/`action`/`children` are ignored.
    separator: bool = false,
    /// Called when this branch's popup is opened (a11y + binding notification). null for leaves +
    /// separators. Same signature as `action`; the context is `on_open_ctx` if set, else falls back to
    /// `ctx` (so a branch that sets `ctx` can share the same context for both open-notify and its action).
    on_open: ?*const fn (ctx: ?*anyopaque) void = null,
    /// Context pointer for `on_open`. When null, `ctx` is used instead.
    on_open_ctx: ?*anyopaque = null,
    /// The row's author-assigned automation id, the same contract as `ContextMenu.Item.id`. A `ContextMenu`
    /// copies it onto the `Item` it builds for a legacy `children` row, so that row is addressable (and so
    /// actable) on the wire. Empty ⇒ the row is unaddressable: its verb is withheld, as for any other
    /// actable control with no id.
    id: []const u8 = "",

    pub fn isBranch(self: MenuItem) bool {
        return self.children.len > 0;
    }
    pub fn isSeparator(self: MenuItem) bool {
        return self.separator;
    }

    /// Fire `on_open` if set. Backends call this when the branch's popup is about to appear.
    pub fn fireOpen(self: MenuItem) void {
        if (self.on_open) |cb| cb(self.on_open_ctx orelse self.ctx);
    }
};

/// The display text + mnemonic char parsed out of a raw `&`-marked label. `text` is the label with the
/// marker `&` removed (`&&` collapsed to a single literal `&`); `mnemonic` is the char that followed a
/// lone `&` (lowercased for case-insensitive Alt-matching), or null if the label had none.
pub const Mnemonic = struct {
    text: []const u8, // display text, marker stripped — slice into the caller buffer
    mnemonic: ?u8 = null, // the accelerator char (ASCII-lowercased), or null
};

/// Parse `&`-mnemonics out of `raw` into `buf` (the display text is written there). `&x` ⇒ mnemonic `x`
/// (lowercased), the `&` dropped; `&&` ⇒ a literal `&` in the display text, not a mnemonic; a trailing
/// lone `&` is dropped. The FIRST lone `&` wins the mnemonic (subsequent `&x` are passed through as text,
/// matching win32). Returns the display slice (into `buf`) + the mnemonic. `error.NoSpace` if `buf` is
/// too small for the display text.
pub fn parseMnemonic(buf: []u8, raw: []const u8) error{NoSpace}!Mnemonic {
    return scanMnemonic(buf, raw);
}

/// The mnemonic char of `raw` without needing a display buffer (for binding an accelerator table). The same scan as
/// `parseMnemonic` with no output, so the two always agree: the ASCII-lowercased alphanumeric after the first lone
/// `&` that has one (an `&-` is passed through as text and does not end the search), or null.
pub fn mnemonicOf(raw: []const u8) ?u8 {
    const m = scanMnemonic(null, raw) catch unreachable; // no buffer, no NoSpace
    return m.mnemonic;
}

/// The one scanner behind `parseMnemonic` (output into `buf`) and `mnemonicOf` (`buf` null: nothing written).
fn scanMnemonic(buf: ?[]u8, raw: []const u8) error{NoSpace}!Mnemonic {
    var n: usize = 0;
    var mnem: ?u8 = null;
    var i: usize = 0;
    while (i < raw.len) {
        const c = raw[i];
        if (c == '&') {
            if (i + 1 < raw.len and raw[i + 1] == '&') {
                // "&&" ⇒ a literal '&' in the display text
                try put(buf, &n, '&');
                i += 2;
                continue;
            }
            if (i + 1 < raw.len) {
                // "&x" ⇒ x is the mnemonic (first one wins); emit x as display text
                const x = raw[i + 1];
                if (mnem == null and isAlnum(x)) mnem = std.ascii.toLower(x);
                try put(buf, &n, x);
                i += 2;
                continue;
            }
            // trailing lone '&' ⇒ dropped
            i += 1;
            continue;
        }
        try put(buf, &n, c);
        i += 1;
    }
    return .{ .text = if (buf) |b| b[0..n] else "", .mnemonic = mnem };
}

fn put(buf: ?[]u8, n: *usize, c: u8) error{NoSpace}!void {
    if (buf) |b| {
        if (n.* >= b.len) return error.NoSpace;
        b[n.*] = c;
    }
    n.* += 1;
}

fn isAlnum(c: u8) bool {
    return std.ascii.isAlphanumeric(c);
}

/// Count every selectable (action-bearing OR branch) item in a menu forest, recursively — the number of
/// distinct command slots a backend must allocate ids for. Separators don't count. A backend walks the
/// same preorder to assign + route ids (see win32's menu-id namespacing), so this is the id budget.
pub fn countCommands(items: []const MenuItem) usize {
    var n: usize = 0;
    for (items) |it| {
        if (it.isSeparator()) continue;
        if (it.isBranch()) {
            n += countCommands(it.children); // a branch itself gets a popup, not a command id
        } else {
            n += 1; // a leaf is one command slot
        }
    }
    return n;
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "parseMnemonic: &x strips the marker and yields the lowercased accelerator" {
    var buf: [32]u8 = undefined;
    const m = try parseMnemonic(&buf, "&File");
    try testing.expectEqualStrings("File", m.text);
    try testing.expectEqual(@as(?u8, 'f'), m.mnemonic);
    const m2 = try parseMnemonic(&buf, "E&xit");
    try testing.expectEqualStrings("Exit", m2.text);
    try testing.expectEqual(@as(?u8, 'x'), m2.mnemonic);
}

test "parseMnemonic: && is a literal ampersand, not a mnemonic" {
    var buf: [32]u8 = undefined;
    const m = try parseMnemonic(&buf, "Save && Exit");
    try testing.expectEqualStrings("Save & Exit", m.text);
    try testing.expectEqual(@as(?u8, null), m.mnemonic);
}

test "parseMnemonic: no marker ⇒ text unchanged, no mnemonic; first lone & wins" {
    var buf: [32]u8 = undefined;
    const m = try parseMnemonic(&buf, "Plain");
    try testing.expectEqualStrings("Plain", m.text);
    try testing.expectEqual(@as(?u8, null), m.mnemonic);
    const m2 = try parseMnemonic(&buf, "&Save &As");
    try testing.expectEqualStrings("Save As", m2.text); // both &'s stripped from display
    try testing.expectEqual(@as(?u8, 's'), m2.mnemonic); // first one wins
}

test "mnemonicOf: matches parseMnemonic without a buffer" {
    try testing.expectEqual(@as(?u8, 'f'), mnemonicOf("&File"));
    try testing.expectEqual(@as(?u8, 'x'), mnemonicOf("E&xit"));
    try testing.expectEqual(@as(?u8, null), mnemonicOf("&& literal"));
    try testing.expectEqual(@as(?u8, null), mnemonicOf("Plain"));
}

test "mnemonicOf agrees with parseMnemonic on every case, including a non-alphanumeric '&-' before the real one (01M970B92)" {
    var buf: [64]u8 = undefined;
    for ([_][]const u8{ "&File", "E&xit", "&& literal", "Plain", "&-mode &File", "a && &b", "trail &", "&", "& x", "&&&F", "" }) |raw| {
        const m = try parseMnemonic(&buf, raw);
        try testing.expectEqual(m.mnemonic, mnemonicOf(raw));
    }
    try testing.expectEqual(@as(?u8, 'f'), mnemonicOf("&-mode &File"));
}

test "MenuItem: branch/leaf/separator classification" {
    const exit = MenuItem{ .label = "E&xit" };
    const sep = MenuItem{ .separator = true };
    const file = MenuItem{ .label = "&File", .children = &.{ exit, sep } };
    try testing.expect(file.isBranch());
    try testing.expect(!exit.isBranch());
    try testing.expect(sep.isSeparator());
    try testing.expect(!file.isSeparator());
}

test "countCommands: counts leaves across nested submenus, skipping separators + branches" {
    const open = MenuItem{ .label = "&Open" };
    const save = MenuItem{ .label = "&Save" };
    const sep = MenuItem{ .separator = true };
    const recent = MenuItem{ .label = "&Recent", .children = &.{ open, save } }; // a nested submenu (2 leaves)
    const quit = MenuItem{ .label = "&Quit" };
    const file = MenuItem{ .label = "&File", .children = &.{ recent, sep, quit } }; // 2 (recent) + 1 (quit)
    const help = MenuItem{ .label = "&Help", .children = &.{.{ .label = "&About" }} }; // 1
    const bar = [_]MenuItem{ file, help };
    try testing.expectEqual(@as(usize, 4), countCommands(&bar)); // open, save, quit, about
}
