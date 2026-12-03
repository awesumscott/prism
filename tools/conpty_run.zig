//! conpty-run: run a command attached to a real Windows pseudo console (tracker 01M8XMDMP of 01M8QEP4M).
//!
//! A cross-built Windows exe, run through WSL interop (`scripts/conpty-check.sh`). Interop gives a child no console
//! of its own, so a prism `--mode terminal` program dies with PRISM_ERR_IO (term_windows.zig's `GetConsoleMode`
//! fails). This tool makes the console: CreatePseudoConsole over two pipes, the child attached through
//! STARTUPINFOEX / PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, no cmd.exe in between. Everything the child writes to the
//! console (the VT stream ConPTY synthesises, alt-screen enter and leave included) lands in `--out`; `--in-hex`
//! feeds it input bytes, which ConPTY turns into console key records (what term_windows.zig's `readByte` reads).
//!
//!   conpty-run --out FILE [--cols N] [--rows N] [--timeout-ms N] [--in-hex HEX[,HEX...] [--in-delay-ms N] [--in-gap-ms N]] -- CMD [ARGS...]
//!
//! Each comma-separated HEX chunk is written `--in-gap-ms` after the previous one (the first after `--in-delay-ms`),
//! so a lone ESC can be told from the start of an escape sequence. Exit code: the child's, or 124 on timeout (the
//! child is killed), or 125 when the runner itself failed. The child starts suspended inside a kill-on-close job object, so a
//! crashed runner leaves nothing behind.

const std = @import("std");
const Allocator = std.mem.Allocator;

const HANDLE = *anyopaque;
const BOOL = i32;
const COORD = extern struct { X: i16, Y: i16 };
const STARTUPINFOW = extern struct {
    cb: u32 = @sizeOf(STARTUPINFOW),
    lpReserved: ?[*:0]u16 = null,
    lpDesktop: ?[*:0]u16 = null,
    lpTitle: ?[*:0]u16 = null,
    dwX: u32 = 0,
    dwY: u32 = 0,
    dwXSize: u32 = 0,
    dwYSize: u32 = 0,
    dwXCountChars: u32 = 0,
    dwYCountChars: u32 = 0,
    dwFillAttribute: u32 = 0,
    dwFlags: u32 = 0,
    wShowWindow: u16 = 0,
    cbReserved2: u16 = 0,
    lpReserved2: ?*u8 = null,
    hStdInput: ?HANDLE = null,
    hStdOutput: ?HANDLE = null,
    hStdError: ?HANDLE = null,
};
const STARTUPINFOEXW = extern struct { StartupInfo: STARTUPINFOW = .{ .cb = @sizeOf(STARTUPINFOEXW) }, lpAttributeList: ?*anyopaque = null };
const PROCESS_INFORMATION = extern struct { hProcess: ?HANDLE = null, hThread: ?HANDLE = null, dwProcessId: u32 = 0, dwThreadId: u32 = 0 };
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

const PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE: usize = 0x00020016;
const EXTENDED_STARTUPINFO_PRESENT: u32 = 0x00080000;
const CREATE_SUSPENDED: u32 = 0x00000004;
const WAIT_OBJECT_0: u32 = 0;
const STILL_ACTIVE: u32 = 259;

extern "kernel32" fn CreatePipe(*?HANDLE, *?HANDLE, ?*anyopaque, u32) callconv(.winapi) BOOL;
extern "kernel32" fn CreatePseudoConsole(COORD, HANDLE, HANDLE, u32, *?HANDLE) callconv(.winapi) i32;
extern "kernel32" fn ClosePseudoConsole(HANDLE) callconv(.winapi) void;
extern "kernel32" fn InitializeProcThreadAttributeList(?*anyopaque, u32, u32, *usize) callconv(.winapi) BOOL;
extern "kernel32" fn UpdateProcThreadAttribute(*anyopaque, u32, usize, *anyopaque, usize, ?*anyopaque, ?*usize) callconv(.winapi) BOOL;
extern "kernel32" fn CreateProcessW(?[*:0]const u16, ?[*:0]u16, ?*anyopaque, ?*anyopaque, BOOL, u32, ?*anyopaque, ?[*:0]const u16, *STARTUPINFOEXW, *PROCESS_INFORMATION) callconv(.winapi) BOOL;
extern "kernel32" fn TerminateProcess(HANDLE, u32) callconv(.winapi) BOOL;
extern "kernel32" fn ResumeThread(HANDLE) callconv(.winapi) u32;
extern "kernel32" fn WaitForSingleObject(HANDLE, u32) callconv(.winapi) u32;
extern "kernel32" fn GetExitCodeProcess(HANDLE, *u32) callconv(.winapi) BOOL;
extern "kernel32" fn CloseHandle(HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn CreateJobObjectW(?*anyopaque, ?[*:0]const u16) callconv(.winapi) ?HANDLE;
extern "kernel32" fn SetInformationJobObject(HANDLE, i32, *anyopaque, u32) callconv(.winapi) BOOL;
extern "kernel32" fn AssignProcessToJobObject(HANDLE, HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn PeekNamedPipe(HANDLE, ?*anyopaque, u32, ?*u32, ?*u32, ?*u32) callconv(.winapi) BOOL;
extern "kernel32" fn ReadFile(HANDLE, [*]u8, u32, *u32, ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn WriteFile(HANDLE, [*]const u8, u32, ?*u32, ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn CreateFileW([*:0]const u16, u32, u32, ?*anyopaque, u32, u32, ?HANDLE) callconv(.winapi) ?HANDLE;
extern "kernel32" fn GetStdHandle(u32) callconv(.winapi) ?HANDLE;
extern "kernel32" fn SetStdHandle(u32, ?HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn GetProcessHeap() callconv(.winapi) ?HANDLE;
extern "kernel32" fn HeapAlloc(HANDLE, u32, usize) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
extern "kernel32" fn Sleep(u32) callconv(.winapi) void;
extern "kernel32" fn ExitProcess(u32) callconv(.winapi) noreturn;

var my_stdout: ?HANDLE = null;

fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [1024]u8 = undefined;
    const s = std.mem.print(&buf, fmt, args) catch buf[0..];
    if (my_stdout) |h| _ = WriteFile(h, s.ptr, @intCast(s.len), null, null);
}

fn die(comptime fmt: []const u8, args: anytype) noreturn {
    say("conpty-run: " ++ fmt ++ "\n", args);
    ExitProcess(125);
}

const usage =
    \\usage: conpty-run --out FILE [--cols N] [--rows N] [--timeout-ms N] [--in-hex HEX[,HEX...] [--in-delay-ms N] [--in-gap-ms N]] -- CMD [ARGS...]
    \\
;

/// Move whatever the pipe holds into `file`; returns how many bytes were moved.
fn drain(pipe: HANDLE, file: HANDLE) usize {
    var total: usize = 0;
    var buf: [4096]u8 = undefined;
    while (true) {
        var avail: u32 = 0;
        if (PeekNamedPipe(pipe, null, 0, null, &avail, null) == 0 or avail == 0) return total;
        var got: u32 = 0;
        if (ReadFile(pipe, &buf, @min(avail, buf.len), &got, null) == 0 or got == 0) return total;
        _ = WriteFile(file, &buf, got, null, null);
        total += got;
    }
}

fn quoteArg(alloc: Allocator, list: *std.ArrayList(u8), a: []const u8) !void {
    if (a.len != 0 and std.mem.indexOfAny(u8, a, " \t\"") == null) return list.appendSlice(alloc, a);
    try list.append(alloc, '"');
    for (a) |c| {
        if (c == '"') try list.append(alloc, '\\');
        try list.append(alloc, c);
    }
    try list.append(alloc, '"');
}

pub fn main(init: std.process.Init) !void {
    const alloc = init.arena.allocator();
    my_stdout = GetStdHandle(@bitCast(@as(i32, -11)));
    var it = try std.process.Args.Iterator.initAllocator(init.minimal.args, alloc);
    _ = it.skip();
    var out_path: ?[]const u8 = null;
    var cols: i16 = 80;
    var rows: i16 = 24;
    var timeout_ms: u64 = 30000;
    var in_hex: []const u8 = "";
    var in_delay: u32 = 1500;
    var in_gap: u32 = 300;
    var cmd = std.ArrayList(u8).empty;
    while (it.next()) |a| {
        if (std.mem.eql(u8, a, "--")) {
            while (it.next()) |c| {
                if (cmd.items.len != 0) try cmd.append(alloc, ' ');
                try quoteArg(alloc, &cmd, c);
            }
            break;
        }
        const v = it.next() orelse {
            say("{s}", .{usage});
            ExitProcess(125);
        };
        if (std.mem.eql(u8, a, "--out")) out_path = v else if (std.mem.eql(u8, a, "--cols")) cols = try std.fmt.parseInt(i16, v, 10) else if (std.mem.eql(u8, a, "--rows")) rows = try std.fmt.parseInt(i16, v, 10) else if (std.mem.eql(u8, a, "--timeout-ms")) timeout_ms = try std.fmt.parseInt(u64, v, 10) else if (std.mem.eql(u8, a, "--in-hex")) in_hex = v else if (std.mem.eql(u8, a, "--in-delay-ms")) in_delay = try std.fmt.parseInt(u32, v, 10) else if (std.mem.eql(u8, a, "--in-gap-ms")) in_gap = try std.fmt.parseInt(u32, v, 10) else {
            say("{s}", .{usage});
            ExitProcess(125);
        }
    }
    if (out_path == null or cmd.items.len == 0) {
        say("{s}", .{usage});
        ExitProcess(125);
    }

    // input chunks: HEX,HEX,... decoded up front so a typo fails before anything is launched
    var chunks = std.ArrayList([]u8).empty;
    if (in_hex.len != 0) {
        var cs = std.mem.splitScalar(u8, in_hex, ',');
        while (cs.next()) |h| {
            if (h.len % 2 != 0) die("--in-hex chunk '{s}' has an odd number of digits", .{h});
            const b = try alloc.alloc(u8, h.len / 2);
            _ = std.fmt.hexToBytes(b, h) catch die("--in-hex chunk '{s}' is not hex", .{h});
            try chunks.append(alloc, b);
        }
    }

    const out_w = try std.unicode.utf8ToUtf16LeAllocZ(alloc, out_path.?);
    const file = CreateFileW(out_w.ptr, 0x40000000, 1, null, 2, 0x80, null) orelse die("cannot create {s}", .{out_path.?}); // GENERIC_WRITE, share read, CREATE_ALWAYS
    if (@intFromPtr(file) == std.math.maxInt(usize)) die("cannot create {s}", .{out_path.?});

    var in_read: ?HANDLE = null;
    var in_write: ?HANDLE = null;
    var out_read: ?HANDLE = null;
    var out_write: ?HANDLE = null;
    if (CreatePipe(&in_read, &in_write, null, 0) == 0 or CreatePipe(&out_read, &out_write, null, 0) == 0) die("CreatePipe failed", .{});
    var pc: ?HANDLE = null;
    const hr = CreatePseudoConsole(.{ .X = cols, .Y = rows }, in_read.?, out_write.?, 0, &pc);
    if (hr != 0) die("CreatePseudoConsole failed: HRESULT 0x{x}", .{@as(u32, @bitCast(hr))});
    _ = CloseHandle(in_read.?); // the pseudo console owns these two ends now
    _ = CloseHandle(out_write.?);

    var attr_size: usize = 0;
    _ = InitializeProcThreadAttributeList(null, 1, 0, &attr_size);
    const heap = GetProcessHeap() orelse die("no process heap", .{});
    const attr_list = HeapAlloc(heap, 0, attr_size) orelse die("HeapAlloc failed", .{});
    if (InitializeProcThreadAttributeList(attr_list, 1, 0, &attr_size) == 0) die("InitializeProcThreadAttributeList failed", .{});
    if (UpdateProcThreadAttribute(attr_list, 0, PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, pc.?, @sizeOf(HANDLE), null, null) == 0) die("UpdateProcThreadAttribute failed", .{});

    // the child must get the pseudo console, not our own redirected std handles (interop hands us pipes)
    for ([_]i32{ -10, -11, -12 }) |s| _ = SetStdHandle(@bitCast(s), null);
    var si = STARTUPINFOEXW{ .lpAttributeList = attr_list };
    var pi = PROCESS_INFORMATION{};
    const cmd_w = try std.unicode.utf8ToUtf16LeAllocZ(alloc, cmd.items);
    // kill-on-close job: the child and anything it starts die with the runner, however the runner ends. The child is
    // created suspended and joins the job before its first instruction, so nothing it starts can escape the job.
    const job = CreateJobObjectW(null, null) orelse die("CreateJobObjectW failed", .{});
    var info = JOBOBJECT_EXTENDED_LIMIT_INFORMATION{ .limit_flags = 0x2000 }; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
    if (SetInformationJobObject(job, 9, &info, @sizeOf(@TypeOf(info))) == 0) die("SetInformationJobObject failed", .{}); // JobObjectExtendedLimitInformation
    if (CreateProcessW(null, cmd_w.ptr, null, null, 0, EXTENDED_STARTUPINFO_PRESENT | CREATE_SUSPENDED, null, null, &si, &pi) == 0) die("CreateProcessW failed for '{s}'", .{cmd.items});
    const proc = pi.hProcess.?;
    if (AssignProcessToJobObject(job, proc) == 0) {
        _ = TerminateProcess(proc, 125);
        die("AssignProcessToJobObject failed", .{});
    }
    _ = ResumeThread(pi.hThread.?);
    _ = CloseHandle(pi.hThread.?);

    const start = GetTickCount64();
    var next_chunk: usize = 0;
    var next_at: u64 = start + in_delay;
    var timed_out = false;
    var bytes: usize = 0;
    while (WaitForSingleObject(proc, 20) != WAIT_OBJECT_0) {
        bytes += drain(out_read.?, file);
        const now = GetTickCount64();
        if (next_chunk < chunks.items.len and now >= next_at) {
            _ = WriteFile(in_write.?, chunks.items[next_chunk].ptr, @intCast(chunks.items[next_chunk].len), null, null);
            next_chunk += 1;
            next_at = now + in_gap;
        }
        if (now - start > timeout_ms) {
            timed_out = true;
            _ = TerminateProcess(proc, 124);
            break;
        }
    }
    _ = WaitForSingleObject(proc, 5000);
    var code: u32 = STILL_ACTIVE;
    _ = GetExitCodeProcess(proc, &code);

    // The host flushes its last frame when the console closes. Before Windows 11 24H2, ClosePseudoConsole waits for the
    // host to exit, and the host can be blocked writing into a full output pipe: close it on its own thread and keep
    // draining here until it returns, then until the pipe goes quiet.
    bytes += drain(out_read.?, file);
    var closed = std.atomic.Value(bool).init(false);
    const Closer = struct {
        fn run(h: HANDLE, done: *std.atomic.Value(bool)) void {
            ClosePseudoConsole(h);
            done.store(true, .release);
        }
    };
    if (std.Thread.spawn(.{}, Closer.run, .{ pc.?, &closed })) |t| {
        while (!closed.load(.acquire)) {
            bytes += drain(out_read.?, file);
            Sleep(10);
        }
        t.join();
    } else |_| ClosePseudoConsole(pc.?);
    var quiet: u32 = 0;
    while (quiet < 5) {
        const n = drain(out_read.?, file);
        bytes += n;
        quiet = if (n == 0) quiet + 1 else 0;
        Sleep(20);
    }
    _ = CloseHandle(file);
    say("conpty-run: child exited {d}{s}, {d} output bytes, {d}/{d} input chunks sent\n", .{ code, if (timed_out) " (timeout, killed)" else "", bytes, next_chunk, chunks.items.len });
    ExitProcess(if (timed_out) 124 else code);
}
