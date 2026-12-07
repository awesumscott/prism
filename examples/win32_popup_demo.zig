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
//! This is also the compile-time exercise for the reconcile and its realization steps: nothing else in
//! the tree drives them, and Zig's lazy per-decl analysis means an unreferenced method's body is never
//! actually checked — so this file is load-bearing for catching a real type error, not just a demo.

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

var ctx_menu: prism.ContextMenu = undefined;
var cascade: prism.ContextMenu.Cascade(3) = .{};
var flyout: prism.Popup = undefined;
var flyout_body: prism.TextBlock = undefined;
var completion: prism.CompletionPopup = undefined;
var tip: prism.Tooltip = undefined;

fn cmCut(_: ?*anyopaque) void {
    std.debug.print("ContextMenu: Cut fired\n", .{});
}
fn cmCopy(_: ?*anyopaque) void {
    std.debug.print("ContextMenu: Copy fired\n", .{});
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
    .{ .menu_item = .{ .label = "&Paste", .action = cmCut }, .cap = 5 }, // cap-gated (never held here → grayed)
};

const candidates = [_][]const u8{ "alpha", "beta", "gamma", "delta", "epsilon" };

const bounds = prism.Size{ .w = 640, .h = 240 };

/// The layer's live bounds (the reconcile publishes the window's client size every sync), falling back
/// to the demo's nominal size before the first tick.
fn layerBounds() prism.Size {
    return layer.bounds orelse bounds;
}

fn onRightClickInvoked(c: *prism.Control, _: ?*anyopaque) void {
    ctx_menu = prism.ContextMenu.init(&cm_items);
    ctx_menu.submenu = cascade.hook(); // the host's cascade storage — the OS-opened cascade folds into it
    // Anchor just under the invoking button. `open` pushes the entry; the reconcile does the rest.
    ctx_menu.open(&layer, c, c.rect.x, c.rect.y +| c.rect.h, layerBounds()) catch |err| {
        std.debug.print("ContextMenu.open failed: {}\n", .{err});
    };
}

fn onFlyoutInvoked(c: *prism.Control, _: ?*anyopaque) void {
    flyout_body = prism.TextBlock.init("A flyout, natively hosted (owned WS_POPUP shell).");
    flyout = prism.Popup.init(&flyout_body.control);
    const rect = prism.Popup.rectFor(.{ .w = 220, .h = 20 }, 1, c.rect.x, c.rect.y +| c.rect.h, layerBounds());
    _ = layer.push(&flyout.control, rect, c) catch |err| {
        std.debug.print("overlay push failed: {}\n", .{err});
    };
}

fn onCompleteInvoked(c: *prism.Control, _: ?*anyopaque) void {
    completion = prism.CompletionPopup.init(&candidates);
    completion.on_accept = onCandidateAccepted;
    completion.show(); // the control's own "ready for another open" reset; the push is what OPENS it
    const rect = prism.CompletionPopup.rectFor(&candidates, prism.COMPLETION_POPUP_MAX_VISIBLE, c.last_ctx orelse prism.layout.cell, c.rect.x, c.rect.y +| c.rect.h, layerBounds());
    _ = layer.push(&completion.control, rect, c) catch |err| {
        std.debug.print("overlay push failed: {}\n", .{err});
    };
}
fn onCandidateAccepted(_: ?*anyopaque, chosen: []const u8) void {
    std.debug.print("CompletionPopup: accepted \"{s}\"\n", .{chosen});
}

fn onTooltipInvoked(c: *prism.Control, _: ?*anyopaque) void {
    tip = prism.Tooltip.init("A native tracking tooltip (TTF_TRACK).");
    const rect = prism.Tooltip.rectFor(tip.text, c.rect, layerBounds());
    _ = layer.push(&tip.control, rect, c) catch |err| {
        std.debug.print("overlay push failed: {}\n", .{err});
    };
}

pub fn main() !void {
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
