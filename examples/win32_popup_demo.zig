//! Example: exercises the win32 NATIVE mapping for the "popup family" (`ContextMenu`/`Popup`/
//! `CompletionPopup`) + `Tooltip` (arc 01KW18's Projection 3 slice, `zig build run-win32_popup_demo`,
//! Windows targets only). Four buttons drive the four new `win32.Window` methods:
//!   • "Right-click me"     → `showContextMenu` (a native `TrackPopupMenuEx` cascade)
//!   • "Show flyout"        → `showPopup` (an owned `WS_POPUP` shell hosting an arbitrary child subtree)
//!   • "Show completion…"   → `showCompletionPopup` (the SAME shell hosting a native LISTBOX)
//!   • "Show tooltip"       → `showTooltip` (a shared `TOOLTIPS_CLASS` control in TTF_TRACK mode,
//!     `hideTooltip` on the next click elsewhere — tracker 01KXK2Q75, see `win32_tooltip.zig`'s doc)
//! This is also the compile-time exercise for those four methods + their shared plumbing: nothing else
//! in the tree calls them, and Zig's lazy per-decl analysis means an unreferenced method's body is never
//! actually checked — so this file is load-bearing for catching a real type error, not just a demo.

const std = @import("std");
const prism = @import("prism");
const win32 = @import("prism_win32");

var win: win32.Window = undefined;

var right_click_btn: prism.Button = undefined;
var flyout_btn: prism.Button = undefined;
var complete_btn: prism.Button = undefined;
var tooltip_btn: prism.Button = undefined;
var root_panel: prism.StackPanel = undefined;
var roots: [4]*prism.Control = undefined;

var ctx_menu: prism.ContextMenu = undefined;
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
const cm_items = [_]prism.ContextMenuItem{
    .{ .menu_item = .{ .label = "&Cut", .action = cmCut } },
    .{ .menu_item = .{ .label = "C&opy", .action = cmCopy } },
    .{ .menu_item = .{ .separator = true } },
    .{ .menu_item = .{ .label = "&Paste", .action = cmCut }, .cap = 5 }, // cap-gated (never held here → grayed)
};

const candidates = [_][]const u8{ "alpha", "beta", "gamma", "delta", "epsilon" };

const bounds = prism.Size{ .w = 640, .h = 240 };

fn onRightClickInvoked(c: *prism.Control, _: ?*anyopaque) void {
    win.hideTooltip(); // any other action dismisses a shown tip
    ctx_menu = prism.ContextMenu.init(&cm_items);
    // Anchor just under the invoking button (its arranged rect is already CLIENT coords of `win.hwnd`).
    ctx_menu.control.rect = prism.ContextMenu.rectFor(&cm_items, c.rect.x, c.rect.y +| c.rect.h, bounds);
    win.showContextMenu(&ctx_menu, .{}); // no caps held ⇒ "Paste" shows grayed
}

fn onFlyoutInvoked(c: *prism.Control, _: ?*anyopaque) void {
    win.hideTooltip(); // any other action dismisses a shown tip
    flyout_body = prism.TextBlock.init("A flyout, natively hosted (owned WS_POPUP shell).");
    flyout = prism.Popup.init(&flyout_body.control);
    const rect = prism.Popup.rectFor(.{ .w = 220, .h = 20 }, c.rect.x, c.rect.y +| c.rect.h, bounds);
    win.showPopup(&flyout, rect) catch |err| std.debug.print("showPopup failed: {}\n", .{err});
}

fn onCompleteInvoked(c: *prism.Control, _: ?*anyopaque) void {
    win.hideTooltip(); // any other action dismisses a shown tip
    completion = prism.CompletionPopup.init(&candidates);
    completion.on_accept = onCandidateAccepted;
    const rect = prism.CompletionPopup.rectFor(&candidates, prism.COMPLETION_POPUP_MAX_VISIBLE, c.rect.x, c.rect.y +| c.rect.h, bounds);
    win.showCompletionPopup(&completion, rect) catch |err| std.debug.print("showCompletionPopup failed: {}\n", .{err});
}
fn onCandidateAccepted(_: ?*anyopaque, chosen: []const u8) void {
    std.debug.print("CompletionPopup: accepted \"{s}\"\n", .{chosen});
}

fn onTooltipInvoked(c: *prism.Control, _: ?*anyopaque) void {
    tip = prism.Tooltip.init("A native tracking tooltip (TTF_TRACK).");
    const rect = prism.Tooltip.rectFor(tip.text, c.rect, bounds);
    win.showTooltip(&tip, rect) catch |err| std.debug.print("showTooltip failed: {}\n", .{err});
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
    win.pumpUntilClosed();
    win.deinit();
}
