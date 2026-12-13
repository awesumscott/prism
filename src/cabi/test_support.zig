//! Helpers shared by `cabi_test.zig` and the generated `generated_test.zig` (which imports it as `ts`; gen-cabi
//! emits the import), so each exists once (01M970B9J). Test-only: nothing outside a `test` block reaches it.

const std = @import("std");
const cabi = @import("cabi.zig");

/// A fresh `Tree` on the testing allocator: a leaked buffer fails the test that made it.
pub fn tree() cabi.Tree {
    return cabi.Tree.initWith(std.testing.allocator);
}

/// `tree`'s C handle.
pub fn treePtr(t: *cabi.Tree) ?*cabi.PrismTree {
    return @ptrCast(t);
}

/// Every rendered row `[0, h)` concatenated into `buf` (a row that would overflow it is truncated), returning the
/// byte count. `prism_tree_row_text`'s status propagates as an error: a refused row (no layout yet, a row past the
/// surface) fails the test instead of reading as an empty row.
pub fn rows(t: ?*cabi.PrismTree, h: u16, buf: []u8) !usize {
    var total: usize = 0;
    var y: u16 = 0;
    while (y < h) : (y += 1) {
        var row: [256]u8 = undefined;
        var row_len: usize = 0;
        const rc = cabi.prism_tree_row_text(t, y, &row, row.len, &row_len);
        if (rc != cabi.PRISM_OK) {
            std.debug.print("prism_tree_row_text(row {d}) returned {d}\n", .{ y, rc });
            return error.RowText;
        }
        const take = @min(row_len, buf.len - total);
        @memcpy(buf[total..][0..take], row[0..take]);
        total += take;
    }
    return total;
}

/// Whether the rendered rows `[0, h)`, concatenated, contain `needle` (sidesteps exact-row geometry: border
/// insets, stack order).
pub fn rowsContain(t: ?*cabi.PrismTree, h: u16, needle: []const u8) !bool {
    var buf: [4096]u8 = undefined;
    const n = try rows(t, h, &buf);
    return std.mem.find(u8, buf[0..n], needle) != null;
}

/// The `(ptrs, lens)` pair of a string-array ctor argument (`const uint8_t* const*`, `const size_t*`), over strings
/// that outlive the call (literals): `&sa.ptrs`, `&sa.lens`, `sa.ptrs.len`.
pub fn StrArray(comptime n: usize) type {
    return struct { ptrs: [n]?[*]const u8, lens: [n]usize };
}
pub fn strArray(comptime strs: []const []const u8) StrArray(strs.len) {
    var out: StrArray(strs.len) = undefined;
    for (strs, 0..) |s, i| {
        out.ptrs[i] = s.ptr;
        out.lens[i] = s.len;
    }
    return out;
}
