//! Example: exercises the win32 NATIVE mapping for the "popup family" (`ContextMenu`/`Popup`/
//! `CompletionPopup`) + `Tooltip` (arc 01KW18's Projection 3 slice, `zig build run-win32_popup_demo`,
//! Windows targets only).
//!
//! Every button here does the SAME thing a terminal, framebuffer or C ABI program does to open something
//! that floats: it PUSHES AN ENTRY INTO THE OVERLAY LAYER (rendering-projections.md §3a item 1 — "the
//! layer drives; the view follows"). There is no `win.show*` call anywhere, because there is no second
//! opening API: `Window.sync`'s reconcile turns each entry into the richest native primitive for its
//! kind — a `TrackPopupMenuEx` cascade, the non-activating LISTBOX shell, the tracking tooltip, an
//! owner-draw shell — and every close, whoever originates it, is the entry leaving the layer.
//!
//! This is also a compile-time exercise for the reconcile and its realization steps: Zig's lazy per-decl
//! analysis means an unreferenced method's body is never actually checked, so a driver is load-bearing for
//! catching a real type error. `win32_gallery` (its checks pages) drives the same reconcile with menus,
//! a flyout and the Repl's completion popup; this file adds the tooltip and the plain completion popup.

const std = @import("std");
const prism = @import("prism");
const win32 = @import("prism_win32");

var win: win32.Window = undefined;
var layer: prism.OverlayLayer = .{};

var right_click_btn: prism.Button = undefined;
var flyout_btn: prism.Button = undefined;
var complete_btn: prism.Button = undefined;
var tooltip_btn: prism.Button = undefined;
var root_panel: prism.StackPanel = undefined;
var roots: [4]*prism.Control = undefined;

var cascade: prism.ContextMenu.Cascade(3) = .{};
/// Built once; each open is `close` + `resetForOpen` + `open`, never a re-`init`.
var ctx_menu: prism.ContextMenu = blk: {
    var m = prism.ContextMenu.init(&cm_items);
    m.submenu = cascade.hook(); // the host's cascade storage — the OS-opened cascade folds into it
    break :blk m;
};
var flyout_body: prism.TextBlock = prism.TextBlock.init("A flyout, natively hosted (owned WS_POPUP shell).");
var flyout: prism.Popup = prism.Popup.init(&flyout_body.control);
var completion: prism.CompletionPopup = prism.CompletionPopup.init(&candidates);
var tip: prism.Tooltip = prism.Tooltip.init("A native tracking tooltip (TTF_TRACK).");

fn cmCut(_: ?*anyopaque) void {
    std.debug.print("ContextMenu: Cut fired\n", .{});
}
fn cmCopy(_: ?*anyopaque) void {
    std.debug.print("ContextMenu: Copy fired\n", .{});
}
fn cmPaste(_: ?*anyopaque) void {
    std.debug.print("ContextMenu: Paste fired\n", .{});
}
fn cmPasteSpecial(_: ?*anyopaque) void {
    std.debug.print("ContextMenu: Paste Special fired\n", .{});
}
const cm_sub = [_]prism.ContextMenuItem{
    .{ .menu_item = .{ .label = "Paste &Special", .action = cmPasteSpecial } },
};
const cm_items = [_]prism.ContextMenuItem{
    .{ .menu_item = .{ .label = "&Cut", .action = cmCut } },
    .{ .menu_item = .{ .label = "C&opy", .action = cmCopy } },
    .{ .menu_item = .{ .separator = true } },
    .{ .menu_item = .{ .label = "&More" }, .sub_items = &cm_sub }, // a cascade: subsumed into ONE OS menu
    .{ .menu_item = .{ .label = "&Paste", .action = cmPaste }, .cap = @fromBackingInt(@intCast(5)) }, // cap-gated (never held here → grayed)
};

const candidates = [_][]const u8{ "alpha", "beta", "gamma", "delta", "epsilon" };

const bounds = prism.Size{ .w = 640, .h = 240 };

// The reconcile publishes the window's client size as `layer.bounds` every sync, so every open below
// sizes against it: before the first tick there is none, and `open` answers `error.NoBounds`.

fn onRightClickInvoked(c: *prism.Control, _: ?*anyopaque) void {
    ctx_menu.close(); // a second invoke moves the menu: close it, then open it again
    ctx_menu.resetForOpen();
    // Anchor just under the invoking button. `open` pushes the entry; the reconcile does the rest.
    ctx_menu.open(&layer, c, c.rect.x, c.rect.y +| c.rect.h) catch |err| {
        std.debug.print("ContextMenu.open failed: {}\n", .{err});
    };
}

fn onFlyoutInvoked(c: *prism.Control, _: ?*anyopaque) void {
    _ = layer.remove(&flyout.control); // reinvoked while open: reopen at the button, never a second push
    flyout.openIn(&layer, c, c.rect.x, c.rect.y +| c.rect.h, c.last_ctx orelse prism.layout.cell) catch |err| {
        std.debug.print("overlay open failed: {}\n", .{err});
    };
}

fn onCompleteInvoked(c: *prism.Control, _: ?*anyopaque) void {
    _ = layer.remove(&completion.control);
    completion.show(); // the control's own "ready for another open" reset; the push is what OPENS it
    completion.openIn(&layer, c, c.last_ctx orelse prism.layout.cell, c.rect.x, c.rect.y +| c.rect.h) catch |err| {
        std.debug.print("overlay open failed: {}\n", .{err});
    };
}
fn onCandidateAccepted(_: ?*anyopaque, chosen: []const u8) void {
    std.debug.print("CompletionPopup: accepted \"{s}\"\n", .{chosen});
}

fn onTooltipInvoked(c: *prism.Control, _: ?*anyopaque) void {
    _ = layer.remove(&tip.control);
    tip.openIn(&layer, c) catch |err| {
        std.debug.print("overlay open failed: {}\n", .{err});
    };
}

pub fn main() !void {
    completion.on_accept = onCandidateAccepted;
    right_click_btn = prism.Button.init("Right-click me (context menu)", &.{.{ .verb = .invoke, .handler = onRightClickInvoked }});
    flyout_btn = prism.Button.init("Show flyout (popup)", &.{.{ .verb = .invoke, .handler = onFlyoutInvoked }});
    complete_btn = prism.Button.init("Show completion popup", &.{.{ .verb = .invoke, .handler = onCompleteInvoked }});
    tooltip_btn = prism.Button.init("Show tooltip (native TTF_TRACK)", &.{.{ .verb = .invoke, .handler = onTooltipInvoked }});

    roots = .{ &right_click_btn.control, &flyout_btn.control, &complete_btn.control, &tooltip_btn.control };
    root_panel = prism.StackPanel.init(roots[0..]);

    win = try win32.Window.open("prism win32 popup-family demo", @intCast(bounds.w), @as(i32, @intCast(bounds.h)) + 20);
    try win.present(&root_panel.control);
    win.setOverlay(&layer); // §3a item 1: the layer is this window's one source of floating open-state
    win.startSync(); // the reconcile rides the sync tick, so a pushed entry is realized on the next one
    win.pumpUntilClosed();
    win.deinit();
}
