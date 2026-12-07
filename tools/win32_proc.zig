//! win32_proc: what tools/win32_drive.zig and tools/conpty_run.zig share for starting a Windows child (tracker 01M970B8Z).
//!
//! Imported by both tools by relative path. The std.os.windows process types, a kill-on-close job object, the
//! suspended-create / assign-to-job / resume launch, the CreateFileW failure check, a bounded print, and MSVCRT
//! argument quoting (a pure function, host-tested: `zig build test`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const windows = std.os.windows;

pub const HANDLE = windows.HANDLE;
pub const STARTUPINFOW = windows.STARTUPINFOW;
pub const PROCESS_INFORMATION = windows.PROCESS.INFORMATION;
/// STARTUPINFOEXW: pass `&ex.StartupInfo` to `launchInJob` with `extended_startupinfo_present` set.
pub const STARTUPINFOEXW = extern struct { StartupInfo: STARTUPINFOW, lpAttributeList: ?*anyopaque };

const JOBOBJECT_EXTENDED_LIMIT_INFORMATION = extern struct {
    per_process_user_time: i64 = 0,
    per_job_user_time: i64 = 0,
    limit_flags: u32 = 0,
    min_working_set: usize = 0,
    max_working_set: usize = 0,
    active_process_limit: u32 = 0,
    affinity: usize = 0,
    priority_class: u32 = 0,
    scheduling_class: u32 = 0,
    io_counters: [6]u64 = @splat(0),
    process_memory_limit: usize = 0,
    job_memory_limit: usize = 0,
    peak_process_memory: usize = 0,
    peak_job_memory: usize = 0,
};

const JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE: u32 = 0x2000;
const JobObjectExtendedLimitInformation: i32 = 9;

extern "kernel32" fn CreateJobObjectW(?*anyopaque, ?[*:0]const u16) callconv(.winapi) ?HANDLE;
extern "kernel32" fn SetInformationJobObject(HANDLE, i32, *anyopaque, u32) callconv(.winapi) i32;
extern "kernel32" fn AssignProcessToJobObject(HANDLE, HANDLE) callconv(.winapi) i32;
extern "kernel32" fn TerminateProcess(HANDLE, u32) callconv(.winapi) i32;
extern "kernel32" fn ResumeThread(HANDLE) callconv(.winapi) u32;
extern "kernel32" fn CloseHandle(HANDLE) callconv(.winapi) i32;

/// A STARTUPINFOW with `cb` set and every other field zero (std's has no defaults).
pub fn startupInfo() STARTUPINFOW {
    var si = std.mem.zeroInit(STARTUPINFOW, .{});
    si.cb = @sizeOf(STARTUPINFOW);
    return si;
}

/// CreateFileW's result as a usable handle: null when the call failed (null or INVALID_HANDLE_VALUE).
pub fn validHandle(h: ?HANDLE) ?HANDLE {
    const v = h orelse return null;
    return if (v == windows.INVALID_HANDLE_VALUE) null else v;
}

/// `fmt` printed into `buf`, truncated when it does not fit. Never reads past what was written.
pub fn boundedPrint(buf: []u8, comptime fmt: []const u8, args: anytype) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    w.print(fmt, args) catch {};
    return w.buffered();
}

/// A job object whose processes all die when its last handle closes (so a crashed tool leaves nothing behind).
pub fn createKillOnCloseJob() error{JobFailed}!HANDLE {
    const j = CreateJobObjectW(null, null) orelse return error.JobFailed;
    var info: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = .{ .limit_flags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE };
    if (SetInformationJobObject(j, JobObjectExtendedLimitInformation, &info, @sizeOf(@TypeOf(info))) == 0) {
        _ = CloseHandle(j);
        return error.JobFailed;
    }
    return j;
}

pub const LaunchError = error{ CreateProcessFailed, AssignFailed };

pub const Launched = struct { process: HANDLE, pid: u32 };

/// Start `cmd_w` suspended, put it in `job`, then resume it, so nothing it starts can escape the job. When the
/// assignment fails the child is terminated, never left running outside the job. `flags` is OR-ed with
/// CREATE_SUSPENDED. The caller owns the returned process handle; the thread handle is closed here.
pub fn launchInJob(
    job: HANDLE,
    cmd_w: [:0]u16,
    cwd_w: ?[*:0]const u16,
    si: *STARTUPINFOW,
    flags: windows.CreateProcessFlags,
) LaunchError!Launched {
    var f = flags;
    f.create_suspended = true;
    var pi: PROCESS_INFORMATION = undefined;
    if (!windows.kernel32.CreateProcessW(null, cmd_w.ptr, null, null, .FALSE, f, null, cwd_w, si, &pi).toBool()) return error.CreateProcessFailed;
    if (AssignProcessToJobObject(job, pi.hProcess) == 0) {
        _ = TerminateProcess(pi.hProcess, 125);
        _ = CloseHandle(pi.hThread);
        _ = CloseHandle(pi.hProcess);
        return error.AssignFailed;
    }
    _ = ResumeThread(pi.hThread);
    _ = CloseHandle(pi.hThread);
    return .{ .process = pi.hProcess, .pid = pi.dwProcessId };
}

/// Append `a` to `list` as one command-line argument under the MSVCRT rules: quoted when empty or holding a space,
/// tab, newline or quote; backslashes are literal except a run of them before a quote (or before the closing quote),
/// which is doubled, and a quote inside gets a backslash.
pub fn quoteArg(alloc: Allocator, list: *std.ArrayList(u8), a: []const u8) !void {
    if (a.len != 0 and std.mem.indexOfAny(u8, a, " \t\n\x0b\"") == null) return list.appendSlice(alloc, a);
    try list.append(alloc, '"');
    var slashes: usize = 0;
    for (a) |c| {
        if (c == '\\') {
            slashes += 1;
            continue;
        }
        // a run before a quote is doubled, plus one more to escape the quote itself
        try list.appendNTimes(alloc, '\\', if (c == '"') slashes * 2 + 1 else slashes);
        slashes = 0;
        try list.append(alloc, c);
    }
    try list.appendNTimes(alloc, '\\', slashes * 2); // a run before the closing quote
    try list.append(alloc, '"');
}

test "quoteArg: MSVCRT rules" {
    const t = std.testing;
    const cases = [_]struct { in: []const u8, want: []const u8 }{
        .{ .in = "plain", .want = "plain" },
        .{ .in = "", .want = "\"\"" },
        .{ .in = "two words", .want = "\"two words\"" },
        .{ .in = "C:\\some dir\\", .want = "\"C:\\some dir\\\\\"" }, // trailing backslash doubled before the closing quote
        .{ .in = "C:\\nospace\\", .want = "C:\\nospace\\" }, // no special char: untouched
        .{ .in = "say \"hi\"", .want = "\"say \\\"hi\\\"\"" },
        .{ .in = "a\\\"b", .want = "\"a\\\\\\\"b\"" }, // backslash then quote: 2n+1 backslashes
        .{ .in = "x \\\\\"y", .want = "\"x \\\\\\\\\\\"y\"" },
        .{ .in = "back\\slash in", .want = "\"back\\slash in\"" }, // a lone backslash mid-argument stays single
    };
    for (cases) |c| {
        var list = std.ArrayList(u8).empty;
        defer list.deinit(t.allocator);
        try quoteArg(t.allocator, &list, c.in);
        try t.expectEqualStrings(c.want, list.items);
    }
}

test "boundedPrint truncates instead of reading the undefined tail" {
    var buf: [8]u8 = undefined;
    try std.testing.expectEqualStrings("abc", boundedPrint(&buf, "{s}", .{"abc"}));
    try std.testing.expectEqualStrings("12345678", boundedPrint(&buf, "{s}", .{"123456789012"}));
}
