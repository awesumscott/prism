//! The shared, platform-free `buildTree` — ONE prism program presented many ways. This file names NO
//! backend: it builds a `*Control` tree (the whole program — controls + a `Signal`-bound value + a
//! cap-gated field + handlers + the semantic face) and returns its root. `dashboard.zig` (terminal) and
//! `runapp_demo.zig` (`runApp` + `--mode`) both import it, so the tree is authored once and the only thing
//! that differs is the driver (2 lines in `dashboard.zig`, a `runApp` call in `runapp_demo.zig`). This is the founding thesis made concrete: the retained tree IS
//! the program; the projection is a runtime choice.

const std = @import("std");
const prism = @import("prism");

pub const ADMIN: prism.Cap = @fromBackingInt(@intCast(1)); // a held cap that gates Delete
pub const SECRET: prism.Cap = @fromBackingInt(@intCast(2)); // a held cap that gates the API-key field

// The whole app's mutable state + controls live in one heap struct so the tree's node addresses are
// stable (controls point at each other) and outlive the builder frame. A real app would split a VM out;
// this keeps the demo to one allocation.
pub const App = struct {
    status: prism.Signal([]const u8),

    title: prism.TextBlock,
    l_status: prism.TextBlock,
    v_status: prism.TextBlock,
    l_uni: prism.TextBlock,
    v_uni: prism.TextBlock,
    btn_save: prism.Button,
    btn_del: prism.Button,
    l_save: prism.TextBlock,
    l_del: prism.TextBlock,
    l_key: prism.TextBlock,
    v_key: prism.TextBlock,
    l_opt: prism.TextBlock,
    cb_wrap: prism.Checkbox,

    grid: prism.Grid,
    stack: prism.StackPanel,
    border: prism.Border,

    grid_kids: [12]*prism.Control,
    stack_kids: [2]*prism.Control,
    focus_items: [3]*prism.Control,

    fn onSave(_: *prism.Control, ctx: ?*anyopaque) void {
        const self: *App = @ptrCast(@alignCast(ctx.?));
        self.status.set("status: saved (verb invoke)");
    }

    fn onDelete(_: *prism.Control, ctx: ?*anyopaque) void {
        const self: *App = @ptrCast(@alignCast(ctx.?));
        self.status.set("status: deleted (verb invoke, ADMIN held)");
    }

    fn mkLabel(field: *prism.TextBlock, text: []const u8) void {
        field.* = prism.TextBlock.init(text);
        field.control.role = .label;
        field.control.name = text;
    }

    fn wire(self: *App) !void {
        self.status = prism.Signal([]const u8).init("status: idle");

        self.title = prism.TextBlock.init("the enix annex · prism — one tree, many projections");
        self.title.control.style.fg = .green;

        App.mkLabel(&self.l_status, "status");
        self.v_status = prism.TextBlock.init("");
        try self.v_status.bindText(&self.status);
        self.v_status.control.style.fg = .cyan;

        App.mkLabel(&self.l_uni, "unicode");
        self.v_uni = prism.TextBlock.init("日本 café ☕ 😀 🇺🇸");
        self.v_uni.control.style.fg = .cyan;

        App.mkLabel(&self.l_save, "save");
        self.btn_save = prism.Button.init("Save", &.{.{ .verb = .invoke, .handler = onSave }});
        self.btn_save.control.ctx = self;

        App.mkLabel(&self.l_del, "delete");
        self.btn_del = prism.Button.init("Delete", &.{.{ .verb = .invoke, .cap = ADMIN, .handler = onDelete }}); // gated
        self.btn_del.control.ctx = self;

        App.mkLabel(&self.l_key, "api key");
        self.v_key = prism.TextBlock.init("sk-•••");
        self.v_key.control.role = .field;
        self.v_key.control.name = "API key";
        self.v_key.control.observe_cap = SECRET; // unobservable without SECRET…
        self.v_key.control.tombstone = true; // …but sealed, not silently omitted

        App.mkLabel(&self.l_opt, "options");
        self.cb_wrap = prism.Checkbox.init("wrap text", false);

        self.grid_kids = .{
            &self.l_status.control, &self.v_status.control,
            &self.l_uni.control,    &self.v_uni.control,
            &self.l_save.control,   &self.btn_save.control,
            &self.l_del.control,    &self.btn_del.control,
            &self.l_key.control,    &self.v_key.control,
            &self.l_opt.control,    &self.cb_wrap.control,
        };
        self.grid = try prism.Grid.init(&cols, &grid_rows, &self.grid_kids, &place);
        self.grid.control.role = .group;
        self.grid.control.name = "settings";

        self.stack_kids = .{ &self.title.control, &self.grid.control };
        self.stack = prism.StackPanel.init(&self.stack_kids);
        self.border = prism.Border.init(&self.stack.control);
        self.border.control.style.fg = .blue;

        self.focus_items = .{ &self.btn_save.control, &self.btn_del.control, &self.cb_wrap.control };
    }
};

// Grid track defs + placement are comptime-constant (no self-pointers) ⇒ module statics, shared by the
// pointers the App wires up at runtime.
const cols = [_]prism.Track{ .{ .fixed = 9 }, .{ .star = 1 } };
const grid_rows = [_]prism.Track{ .auto, .auto, .auto, .auto, .auto, .auto };
const place = [_]prism.GridPos{
    .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 },
    .{ .row = 1, .col = 0 }, .{ .row = 1, .col = 1 },
    .{ .row = 2, .col = 0 }, .{ .row = 2, .col = 1 },
    .{ .row = 3, .col = 0 }, .{ .row = 3, .col = 1 },
    .{ .row = 4, .col = 0 }, .{ .row = 4, .col = 1 },
    .{ .row = 5, .col = 0 }, .{ .row = 5, .col = 1 },
};

/// Build the tree once and return its root. The `App` is heap-allocated (stable node addresses, outlives
/// the call). The matching `runApp` builder signature; `dashboard.zig` also calls this and reads
/// `app(root).focus_items` for its focus order.
pub fn buildTree(alloc: std.mem.Allocator) anyerror!*prism.Control {
    const a = try alloc.create(App);
    try a.wire();
    return &a.border.control;
}

/// Recover the owning `App` from the tree root (the `border` is the last field referenced by the root's
/// `control`). Lets a terminal driver read `focus_items` off the shared tree.
pub fn app(root: *prism.Control) *App {
    const border: *prism.Border = @fieldParentPtr("control", root);
    return @fieldParentPtr("border", border);
}

/// `runApp`'s `focus_from` resolver: the Tab/arrow order for `terminal` mode, read off the built tree.
pub fn focusItems(root: *prism.Control) []const *prism.Control {
    return &app(root).focus_items;
}
