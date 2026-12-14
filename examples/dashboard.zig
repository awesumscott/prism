//! Example: the interactive dashboard over a REAL terminal. It shares ONE tree with `runapp_demo.zig`
//! (the platform-free `app_tree.zig` `buildTree`) — this file is just the terminal *driver*: build the
//! shared tree, then hand it + its focus order to the `prism_terminal` runtime, which owns the terminal
//! (raw mode + alt-screen) and the frame loop. Tab/Shift-Tab cycle focus, Enter/Space activates the focused
//! control (Save writes a bound `Signal`; Delete is cap-gated and refuses), the checkbox toggles. `q`/Esc/
//! Ctrl-C quits. The duplication with the multi-projection demo is GONE: same tree, the only difference is
//! this 2-line driver vs. `runApp`'s `--mode` dispatch (`zig build run-dashboard`).

const std = @import("std");
const terminal = @import("prism_terminal");
const tree = @import("app_tree.zig");

pub fn main() !void {
    const root = try tree.buildTree(std.heap.page_allocator);
    try terminal.run(root, tree.focusItems(root));
}
