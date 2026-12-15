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

pub const mnemonic = @import("../core/mnemonic.zig");
pub const Mnemonic = mnemonic.Mnemonic;
pub const parseMnemonic = mnemonic.parseMnemonic;
pub const mnemonicOf = mnemonic.mnemonicOf;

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
