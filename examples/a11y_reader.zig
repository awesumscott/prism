//! Example: the AT-style accessibility consumer (`zig build run-a11y_reader`).
//!
//! Drives `semanticView` with `A11yReader` over the shared `app_tree.zig` Control tree (the same
//! tree the dashboard, projections, and runapp_demo examples use). Shows two views:
//!   • capless viewer — what a screen reader / untrusted agent observes (Delete invoke hidden,
//!     API key SEALED not named, because the tree's tombstone = true for that field).
//!   • full-authority viewer (ADMIN + SECRET) — what the owner observes.
//!
//! The output proves the a11y thesis: one tree → multiple reading-order transcripts, determined
//! at runtime by cap-set, with the same redaction guarantee as the agent-substrate (SemanticWire).

const std = @import("std");
const prism = @import("prism");
const app_tree = @import("app_tree.zig");

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    const root = try app_tree.buildTree(alloc);
    const a = app_tree.app(root);

    // The a11y reader operates on the FORM (settings grid) — the interesting sub-tree with
    // mixed-cap nodes.  The border/stack above it are layout-only and carry no semantic name.
    const form: *prism.Control = &a.grid.control;

    // ── View 1: capless AT (a screen reader with no special authority) ────────────────────────────
    std.debug.print("=== A11yReader — capless viewer (no caps held) ===\n", .{});
    var capless = prism.A11yReader{};
    prism.semanticView(form, .{ .host_focused = true, .overlay = null }, &capless);
    var buf1: [4096]u8 = undefined;
    const narration1 = capless.narrate(&buf1);
    std.debug.print("{s}\n", .{narration1});

    std.debug.print("  entries: {d} | overflowed: {}\n\n", .{ capless.slice().len, capless.overflowed });

    // ── View 2: full-authority AT (ADMIN + SECRET) ────────────────────────────────────────────────
    std.debug.print("=== A11yReader — full-authority viewer (ADMIN + SECRET) ===\n", .{});
    var full = prism.A11yReader{};
    prism.semanticView(form, .{ .caps = .{ .held = &.{ app_tree.ADMIN, app_tree.SECRET } }, .host_focused = true, .overlay = null }, &full);
    var buf2: [4096]u8 = undefined;
    const narration2 = full.narrate(&buf2);
    std.debug.print("{s}\n", .{narration2});

    std.debug.print("  entries: {d} | overflowed: {}\n\n", .{ full.slice().len, full.overflowed });

    // ── Structural assertion: "API key" bytes must not appear in the capless transcript ────────────
    // This mirrors the load-bearing unit test, as a runtime demonstration.
    const arena_capless = capless.names.buf[0..capless.names.len];
    const leaked = std.mem.indexOf(u8, arena_capless, "API key") != null;
    if (leaked) {
        std.debug.print("ERROR: 'API key' bytes found in capless name arena — redaction FAILED\n", .{});
        std.process.exit(1);
    }
    std.debug.print("Redaction check PASSED: 'API key' absent from capless name arena ({d} bytes)\n", .{capless.names.len});

    // ── Relationship to SemanticWire (agent substrate) ────────────────────────────────────────────
    // Both sinks live on the same semanticView chassis. SemanticWire preserves tree nesting (for
    // cross-process paging); A11yReader flattens to document order (for an AT that reads linearly).
    // The structural redaction guarantee is IDENTICAL: the projection never calls open() for an
    // unobservable node, so neither sink can receive or record a secret name.
    std.debug.print("\nComparison — SemanticWire (structured, nested) over the same tree:\n", .{});
    var wire = prism.SemanticWire{};
    prism.semanticView(form, .{ .host_focused = true, .overlay = null }, &wire);
    std.debug.print("  wire events: {d} (open+close pairs = depth-aware; A11yReader entries: {d} = flat)\n", .{ wire.slice().len, capless.slice().len });
}
