//! The one map from wgz's `Key` to prism's, by tag name (both enums use the DOM `code` names), so neither table can drift
//! from the other unnoticed and no third list exists. A build MODULE, not a file the hosts import by path: `build.zig`
//! creates it once per configuration with that configuration's `prism` and `wgz_input`, and the win32 backend
//! (`win32_keys.zig`) and the desktop adapters (`desktop_wgz.zig`) both import it by name. Each gets the same instance, so
//! the file is in one module per compilation (a path import from both would be "file exists in two modules" on Windows
//! under `-Ddesktop=wgz`).

const std = @import("std");
const prism = @import("prism");
const input = @import("wgz_input");

/// Every wgz key's prism key by tag name, or null when prism has none (`unidentified`, Pause, PrintScreen, the lock keys, the JIS keys).
const key_table = blk: {
    const names = @typeInfo(input.Key).@"enum".field_names;
    var t: [names.len]?prism.Key = undefined;
    for (names, 0..) |n, i| t[i] = if (@hasField(prism.Key, n)) @field(prism.Key, n) else null;
    break :blk t;
};

/// The prism keys wgz has no key for: nothing wgz sends maps to them. Empty since wgz gained `intl_ro`; kept so
/// that a prism key wgz lacks that is not named here does not compile, and so the test notices when wgz gains one.
const no_wgz_source = [_]prism.Key{};

fn hasWgzSource(comptime k: prism.Key) bool {
    return @hasField(input.Key, @tagName(k));
}

comptime {
    for (@typeInfo(prism.Key).@"enum".field_names) |n| {
        const k = @field(prism.Key, n);
        if (!hasWgzSource(k) and std.mem.indexOfScalar(prism.Key, &no_wgz_source, k) == null)
            @compileError("prism.Key." ++ n ++ " has no wgz.input.Key of that name; name it in no_wgz_source or add it to wgz");
    }
}

/// The prism key for a wgz key, or null (the event is dropped) when prism has no key of that name.
pub fn key(k: input.Key) ?prism.Key {
    return key_table[@backingInt(k)];
}

const testing = std.testing;

test "key: every prism key has a wgz key of its name, and every wgz key maps to its name or to nothing" {
    inline for (@typeInfo(prism.Key).@"enum".field_names) |n| {
        const k = @field(prism.Key, n);
        if (comptime hasWgzSource(k)) {
            try testing.expectEqual(@as(?prism.Key, k), key(@field(input.Key, n)));
        } else {
            // Only the named exceptions lack a source, and each is named because wgz really has no such key.
            try testing.expect(std.mem.indexOfScalar(prism.Key, &no_wgz_source, k) != null);
        }
    }
    inline for (no_wgz_source) |k| try testing.expect(!hasWgzSource(k));
    inline for (@typeInfo(input.Key).@"enum".field_names) |n| {
        const got = key(@field(input.Key, n));
        if (@hasField(prism.Key, n)) {
            try testing.expectEqualStrings(n, @tagName(got.?));
        } else {
            try testing.expectEqual(@as(?prism.Key, null), got);
        }
    }
    // wgz keys prism lacks map to nothing; the two orders differ, so an ordinal copy would be wrong.
    try testing.expectEqual(@as(?prism.Key, null), key(.unidentified));
    try testing.expectEqual(@as(?prism.Key, null), key(.pause));
    try testing.expectEqual(@as(?prism.Key, .context_menu), key(.context_menu));
    try testing.expect(@backingInt(input.Key.digit0) != @backingInt(prism.Key.digit0));
}
