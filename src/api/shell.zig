//! One non-interactive command: its output as a file, its exit status by pid.
//!
//! A server starts a command, then any number of clients read the same output
//! file at their own byte offsets and ask whether the command still runs.
//! Between calls the module keeps only the output file and one small record per
//! job, so a client can ask about a command that another request started.
//!
//! The child writes into two pipes and a job thread pumps them into the file.
//! Zig 0.17 can hand a file to a child (`.stdout = .{ .file = f }`), but on
//! Windows std reopens that handle once per stream, so stdout and stderr would
//! hold independent write offsets and overwrite each other. The pump is also
//! the only place that can count bytes, which is what enforces `max_output`.
//!
//! The pump is the child's only parent: it reaps the child, which leaves no
//! zombie, and then records the exit code in `jobs`. The operating system
//! forgets the exit code of a reaped process, hence `status` reads `jobs`
//! before it asks the operating system anything.

const std = @import("std");

/// libc kill with an int signal: signal 0 probes for a pid without sending one.
const libc_kill = @extern(*const fn (c_int, c_int) callconv(.c) c_int, .{ .name = "kill" });
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

/// Largest number of bytes one `read` call returns (1 MiB).
pub const max_read = 1024 * 1024;
/// Largest number of bytes the output file may hold, marker included (64 MiB).
/// The pump stops appending at this size and writes `truncation_marker`; any
/// further output is drained and dropped, so the command never blocks on a
/// full pipe and the file never grows past this size.
pub const max_output = 64 * 1024 * 1024;
/// One line, written once, when output is dropped because of `max_output`.
pub const truncation_marker = std.fmt.comptimePrint(
    "\n[oi: output truncated at {d} MiB; later output was dropped]\n",
    .{max_output / (1024 * 1024)},
);
/// Largest number of jobs whose exit code `status` remembers (64). Older
/// finished jobs leave the table, and `status` then reports `.unknown` for
/// them instead of their exit code.
pub const max_jobs = 64;
/// Bytes the pump asks for on each pipe read (64 KiB).
const read_chunk = 64 * 1024;
/// Milliseconds the pump waits for output before it loops again.
const pump_poll_ms = 100;
/// Exit code recorded when the child ends without a usable status.
const unknown_code: i32 = -1;

const is_windows = builtin.os.tag == .windows;

pub const Start = struct {
    /// Job name, owned by the allocator passed to `start`.
    id: []u8,
    /// Process id of the child.
    pid: u32,
    /// The output file, owned by the allocator passed to `start`.
    out_path: []u8,
    /// Start time on the monotonic clock, in nanoseconds.
    started_ns: i64,
};

pub const Page = struct {
    /// Bytes at `after`; owned by the allocator passed to `read`.
    data: []u8,
    /// The absolute offset to pass as `after` on the next call.
    next: u64,
    /// True when the read reached the end of the file.
    eof: bool,
};

pub const Status = union(enum) { running, exited: i32, unknown };

pub const Error = Allocator.Error ||
    Io.Dir.CreateDirPathError ||
    Io.File.OpenError ||
    Io.File.StatError ||
    Io.File.ReadPositionalError ||
    std.process.SpawnError ||
    std.Thread.SpawnError ||
    error{
        /// `argv` was empty; a command needs at least its program name.
        EmptyArgv,
        /// The child started but the operating system reported no pid, so the
        /// job cannot be tracked by id.
        StartFailed,
        /// `kill` was asked about pid 0, which signals a whole process group.
        InvalidPid,
        /// The process exists but could not be terminated.
        KillFailed,
    };

// ---- start ------------------------------------------------------------------

/// Starts `argv` in `cwd` with stdout and stderr merged into `out_path`.
///
/// `out_path` is created (parents included) and emptied before the child
/// starts, so a client may read it at once. Relative paths resolve against the
/// server's working directory, never against `cwd`. The returned slices are
/// owned by `a`; free them with `a.free`. A command that prints more than
/// `max_output` bytes keeps running with its output dropped.
///
/// Each job costs one thread for the whole life of the command, because that
/// thread is the child's parent and its reader.
pub fn start(a: Allocator, io: Io, cwd: []const u8, argv: []const []const u8, out_path: []const u8) Error!Start {
    if (argv.len == 0) return error.EmptyArgv;

    if (std.fs.path.dirname(out_path)) |parent| try Io.Dir.cwd().createDirPath(io, parent);
    {
        const empty = try Io.Dir.cwd().createFile(io, out_path, .{ .truncate = true });
        empty.close(io);
    }

    const child = try std.process.spawn(io, .{
        .argv = argv,
        .cwd = .{ .path = cwd },
        .environ_map = null,
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
        .create_no_window = true,
    });
    const pid = childPid(child.id) orelse {
        killChild(io, child);
        return error.StartFailed;
    };

    const started_ns: i64 = @intCast(Io.Clock.awake.now(io).toNanoseconds());
    const id = try std.fmt.allocPrint(a, "sh_{d}_{d}", .{ pid, started_ns });
    errdefer a.free(id);
    const owned_path = try a.dupe(u8, out_path);
    errdefer a.free(owned_path);

    const page = std.heap.page_allocator;
    const sink = page.create(Sink) catch {
        killChild(io, child);
        return error.OutOfMemory;
    };
    const path_copy = page.dupe(u8, out_path) catch {
        page.destroy(sink);
        killChild(io, child);
        return error.OutOfMemory;
    };
    sink.* = .{ .io = io, .child = child, .path = path_copy, .pid = pid };

    // Register before the pump may record the exit code: a fast command would
    // otherwise finish into a slot that `start` creates afterwards.
    register(io, pid);
    const thread = std.Thread.spawn(.{}, pump, .{sink}) catch |e| {
        forget(io, pid);
        page.free(path_copy);
        page.destroy(sink);
        killChild(io, child);
        return e;
    };
    thread.detach();

    return .{ .id = id, .pid = pid, .out_path = owned_path, .started_ns = started_ns };
}

/// Kills a child that `start` could not hand to the pump and waits for it, so
/// no process, handle or pipe is left behind.
fn killChild(io: Io, child: std.process.Child) void {
    var doomed = child;
    doomed.kill(io);
}

fn childPid(id: ?std.process.Child.Id) ?u32 {
    const raw = id orelse return null;
    const pid: u32 = if (is_windows) win32.GetProcessId(raw) else @intCast(raw);
    if (pid == 0) return null;
    return pid;
}

// ---- read -------------------------------------------------------------------

/// Reads at most `max` bytes at absolute offset `after` from `out_path`.
///
/// `data` is owned by `a`; free it with `a.free`. No more than `max_read` bytes
/// come back even when `max` is larger, and no byte at or past `max_output` is
/// ever returned, so a client can page a capped file without reading the
/// dropped tail. `after` at or past the end yields empty data and `eof` true. A
/// missing file surfaces as `error.FileNotFound`.
pub fn read(a: Allocator, io: Io, out_path: []const u8, after: u64, max: usize) Error!Page {
    const file = try Io.Dir.cwd().openFile(io, out_path, .{ .allow_directory = false });
    defer file.close(io);
    const size = try file.length(io);
    const want = pageLen(size, after, max);
    const buf = try a.alloc(u8, want);
    errdefer a.free(buf);
    const got = try file.readPositionalAll(io, buf, after);
    if (got == want) return .{ .data = buf, .next = after + got, .eof = after + got >= size };
    // The file shrank between `length` and the read; keep the bytes we got.
    const short = try a.dupe(u8, buf[0..got]);
    a.free(buf);
    return .{ .data = short, .next = after + got, .eof = after + got >= size };
}

fn pageLen(size: u64, after: u64, max: usize) usize {
    const serveable = @min(size, max_output);
    if (after >= serveable) return 0;
    const remaining = serveable - after;
    const cap: u64 = @min(@as(u64, max), @as(u64, max_read));
    return @intCast(@min(remaining, cap));
}

// ---- kill and status --------------------------------------------------------

/// Terminates the process `pid`, and its descendants on Windows.
///
/// A pid that already exited is not an error: nothing is left to stop.
/// `error.KillFailed` means the process exists and refused to die.
pub fn kill(io: Io, pid: u32) Error!void {
    if (pid == 0) return error.InvalidPid;
    switch (status(io, pid)) {
        .running => {},
        .exited, .unknown => return,
    }
    if (is_windows) {
        if (runTaskkill(io, pid)) return;
        // taskkill fails when the process is already gone, which is the state
        // the caller wanted. Ask the operating system, not the table: the pump
        // may not have recorded this exit yet.
        switch (probe(pid)) {
            .running => return error.KillFailed,
            .exited, .unknown => return,
        }
    } else {
        std.posix.kill(@intCast(pid), std.posix.SIG.KILL) catch |e| switch (e) {
            error.ProcessNotFound => {},
            else => return error.KillFailed,
        };
    }
}

/// Reports whether `pid` still runs and, when it ended, its exit code.
///
/// A job this module started answers from its record, because a reaped process
/// loses its exit code. A pid with no record is probed directly. Such a process
/// reports `.exited` while the system still holds its exit code, and `.unknown`
/// once the system has forgotten the pid.
pub fn status(io: Io, pid: u32) Status {
    if (pid == 0) return .unknown;
    if (remembered(io, pid)) |state| return state;
    return probe(pid);
}

fn probe(pid: u32) Status {
    if (is_windows) {
        const handle = win32.OpenProcess(win32.query_limited_information, .FALSE, pid) orelse return .unknown;
        defer _ = win32.CloseHandle(handle);
        var code: std.os.windows.DWORD = 0;
        if (!win32.GetExitCodeProcess(handle, &code).toBool()) return .unknown;
        // Windows keeps STILL_ACTIVE as an exit code value, so a process that
        // exits with 259 reads as running until the pump records its code.
        return if (code == win32.still_active) .running else .{ .exited = @bitCast(code) };
    } else {
        // Signal 0 only probes: a live pid answers 0 or EPERM. Declared with an
        // int signal because std's SIG enum has no value for 0.
        return switch (std.posix.errno(libc_kill(@intCast(pid), 0))) {
            .SUCCESS, .PERM => .running,
            else => .unknown,
        };
    }
}

/// Runs `taskkill /F /T /PID` and reports whether it succeeded. The tree
/// matters: a command is often a shell that started other processes, and
/// killing only its own pid would leave those behind.
fn runTaskkill(io: Io, pid: u32) bool {
    var buf: [16]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "{d}", .{pid}) catch return false;
    var child = std.process.spawn(io, .{
        .argv = &.{ "taskkill", "/F", "/T", "/PID", text },
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
        .create_no_window = true,
    }) catch return false;
    const term = child.wait(io) catch return false;
    return term.success();
}

// ---- job table --------------------------------------------------------------

/// One finished or running job, kept so `status` can answer after the process
/// object is gone. `pid == 0` marks a free slot.
const Job = struct {
    pid: u32 = 0,
    code: i32 = 0,
    done: bool = false,
};

var jobs: [max_jobs]Job = @splat(.{});
var jobs_lock: Io.Mutex = .init;
var jobs_next: usize = 0;

/// Claims a slot for `pid`. A recycled pid replaces its old slot, so the exit
/// code of an earlier process can never be reported for a new one.
fn register(io: Io, pid: u32) void {
    jobs_lock.lockUncancelable(io);
    defer jobs_lock.unlock(io);
    var slot: ?*Job = null;
    for (&jobs) |*job| {
        if (job.pid == pid) {
            slot = job;
            break;
        }
    }
    if (slot == null) for (&jobs) |*job| {
        if (job.pid == 0) {
            slot = job;
            break;
        }
    };
    if (slot == null) for (&jobs) |*job| {
        if (job.done) {
            slot = job;
            break;
        }
    };
    if (slot == null) {
        slot = &jobs[jobs_next];
        jobs_next = (jobs_next + 1) % max_jobs;
    }
    slot.?.* = .{ .pid = pid };
}

fn forget(io: Io, pid: u32) void {
    jobs_lock.lockUncancelable(io);
    defer jobs_lock.unlock(io);
    for (&jobs) |*job| {
        if (job.pid == pid) {
            job.* = .{};
            return;
        }
    }
}

fn markExited(io: Io, pid: u32, code: i32) void {
    jobs_lock.lockUncancelable(io);
    defer jobs_lock.unlock(io);
    for (&jobs) |*job| {
        if (job.pid == pid) {
            job.code = code;
            job.done = true;
            return;
        }
    }
}

fn remembered(io: Io, pid: u32) ?Status {
    jobs_lock.lockUncancelable(io);
    defer jobs_lock.unlock(io);
    for (&jobs) |*job| {
        if (job.pid != pid) continue;
        return if (job.done) .{ .exited = job.code } else .running;
    }
    return null;
}

// ---- the pump ---------------------------------------------------------------

/// What the pump needs after `start` returns. It lives on the page allocator so
/// it does not depend on the caller's allocator, which is often an arena that
/// dies with the request.
const Sink = struct {
    io: Io,
    child: std.process.Child,
    path: []u8,
    pid: u32,
};

/// Drains both pipes into the output file, waits for the child, records the
/// exit code. Runs on its own thread for the whole life of the command.
///
/// A grandchild that inherits the pipes keeps this thread reading until it
/// closes them, so a job whose command leaves such a child behind reports
/// `.running` until then. This is the same limit every pipe reader has.
fn pump(sink: *Sink) void {
    const page = std.heap.page_allocator;
    const io = sink.io;
    const pid = sink.pid;
    const path = sink.path;
    var child = sink.child;
    var code: i32 = unknown_code;
    // Defers run in reverse: the file close (declared later) happens first, so
    // the exit code is published only after the file is complete.
    defer page.free(path);
    defer page.destroy(sink);
    defer markExited(io, pid, code);

    var arena: std.heap.ArenaAllocator = .init(page);
    defer arena.deinit();

    // `start` created the file; opening without truncation keeps the bytes a
    // reader may already have fetched.
    const out: ?Io.File = Io.Dir.cwd().createFile(io, path, .{ .truncate = false }) catch null;
    defer if (out) |file| file.close(io);

    var written: u64 = 0;
    // A missing file means the output cannot be stored. Keep reading anyway:
    // an unread pipe would block the command forever.
    var capped = out == null;

    var files: [2]Io.File = undefined;
    var count: usize = 0;
    if (child.stdout) |file| {
        files[count] = file;
        count += 1;
    }
    if (child.stderr) |file| {
        files[count] = file;
        count += 1;
    }
    if (count > 0) {
        var reader_buf: Io.File.MultiReader.Buffer(2) = undefined;
        var reader: Io.File.MultiReader = undefined;
        const streams = reader_buf.toStreams();
        streams.len = @intCast(count);
        reader.init(arena.allocator(), io, streams, files[0..count]);
        defer reader.deinit();

        while (true) {
            // One wait for both streams. A timeout only means "no output yet".
            var ended = false;
            reader.fill(read_chunk, .{ .duration = .{ .raw = Io.Duration.fromMilliseconds(pump_poll_ms), .clock = .awake } }) catch |e| switch (e) {
                error.Timeout => {},
                else => ended = true,
            };
            for (0..count) |i| {
                const stream = reader.reader(i);
                const got = stream.buffered();
                if (got.len > 0) {
                    if (out) |file| written = appendCapped(file, io, got, written, &capped, max_output);
                }
                stream.tossBuffered();
            }
            if (ended) break;
        }
    }

    const term = child.wait(io) catch null;
    if (term) |t| code = exitCode(t);
}

fn exitCode(term: std.process.Child.Term) i32 {
    return switch (term) {
        // Windows keeps only the low byte of the exit code in this type.
        .exited => |code| code,
        .signal => |sig| 128 + @as(i32, @intCast(@backingInt(sig))),
        else => unknown_code,
    };
}

/// Appends `data` at `written` while keeping the file at or below `limit`.
///
/// Bytes past `limit - truncation_marker.len` are dropped, and the marker is
/// written once at that position; every later call returns without touching
/// the file. A failed write stops the appending for the same reason.
fn appendCapped(file: Io.File, io: Io, data: []const u8, written: u64, capped: *bool, limit: u64) u64 {
    if (capped.*) return written;
    if (limit <= truncation_marker.len) {
        capped.* = true;
        return written;
    }
    const payload_cap = limit - truncation_marker.len;
    var at = written;
    if (at < payload_cap) {
        const take = @min(payload_cap - at, data.len);
        file.writePositionalAll(io, data[0..take], at) catch {
            capped.* = true;
            return at;
        };
        at += take;
    }
    if (at == payload_cap and data.len > 0) {
        file.writePositionalAll(io, truncation_marker, payload_cap) catch {};
        capped.* = true;
        return limit;
    }
    return at;
}

// ---- platform calls ---------------------------------------------------------

/// kernel32 entry points std.os.windows does not declare.
const win32 = if (is_windows) struct {
    const windows = std.os.windows;

    /// Access right needed to read a process' exit code.
    const query_limited_information: windows.DWORD = 0x1000;
    /// The value Windows reports as an exit code while the process still runs.
    const still_active: windows.DWORD = 259;

    extern "kernel32" fn OpenProcess(access: windows.DWORD, inherit: windows.BOOL, pid: windows.DWORD) callconv(.winapi) ?windows.HANDLE;
    extern "kernel32" fn GetExitCodeProcess(process: windows.HANDLE, code: *windows.DWORD) callconv(.winapi) windows.BOOL;
    extern "kernel32" fn CloseHandle(handle: windows.HANDLE) callconv(.winapi) windows.BOOL;
    extern "kernel32" fn GetProcessId(process: windows.HANDLE) callconv(.winapi) windows.DWORD;
} else struct {};

// ---- tests ------------------------------------------------------------------

const testing = std.testing;

fn tempRoot(a: Allocator, io: Io, dir: Io.Dir) ![]u8 {
    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const n = try dir.realPath(io, &buf);
    return a.dupe(u8, buf[0..n]);
}

/// A command that prints one known line and exits 0.
fn echoArgv() []const []const u8 {
    return if (is_windows) &.{ "cmd", "/c", "echo hi" } else &.{ "echo", "hi" };
}

/// A command that prints on stdout and on stderr, then exits 0.
fn bothStreamsArgv() []const []const u8 {
    return if (is_windows) &.{ "cmd", "/c", "echo out & echo err 1>&2" } else &.{ "sh", "-c", "echo out; echo err 1>&2" };
}

/// A command that exits with the code the test expects.
fn exitArgv() []const []const u8 {
    return if (is_windows) &.{ "cmd", "/c", "exit 7" } else &.{"false"};
}

fn expectedExitCode() i32 {
    return if (is_windows) 7 else 1;
}

/// A command that stays alive for longer than the test waits.
fn longArgv() []const []const u8 {
    return if (is_windows) &.{ "ping", "-n", "30", "127.0.0.1" } else &.{ "sleep", "30" };
}

fn waitForExit(io: Io, pid: u32) !i32 {
    var tries: usize = 0;
    while (tries < 500) : (tries += 1) {
        switch (status(io, pid)) {
            .running => {},
            .exited => |code| return code,
            .unknown => return error.TestExpectedRunningJob,
        }
        std.Io.sleep(io, Io.Duration.fromMilliseconds(10), .awake) catch {};
    }
    return error.TestTimedOut;
}

fn isRunning(state: Status) bool {
    return switch (state) {
        .running => true,
        else => false,
    };
}

test "start: a command's output lands in the file and its exit code is reported" {
    const a = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tempRoot(a, io, tmp.dir);
    defer a.free(dir);
    const out_path = try std.fs.path.join(a, &.{ dir, "echo.log" });
    defer a.free(out_path);

    const job = try start(a, io, dir, echoArgv(), out_path);
    defer a.free(job.id);
    defer a.free(job.out_path);
    try testing.expect(job.pid != 0);
    try testing.expect(job.started_ns > 0);
    try testing.expectEqualStrings(out_path, job.out_path);

    try testing.expectEqual(@as(i32, 0), try waitForExit(io, job.pid));

    const page = try read(a, io, out_path, 0, 4096);
    defer a.free(page.data);
    try testing.expect(std.mem.find(u8, page.data, "hi") != null);
    try testing.expect(page.eof);
    try testing.expectEqual(@as(u64, page.data.len), page.next);

    // The same file pages like a file: one byte, then the rest from offset 1.
    const first = try read(a, io, job.out_path, 0, 1);
    defer a.free(first.data);
    try testing.expectEqual(@as(usize, 1), first.data.len);
    try testing.expect(!first.eof);
    const rest = try read(a, io, job.out_path, first.next, 4096);
    defer a.free(rest.data);
    try testing.expect(rest.eof);
    try testing.expectEqual(page.data.len, first.data.len + rest.data.len);
    try testing.expectEqual(page.next, rest.next);

    // The record survives the call, so a later request can still read the code.
    try testing.expectEqual(@as(i32, 0), switch (status(io, job.pid)) {
        .exited => |code| code,
        else => -1,
    });
    try testing.expect(!std.mem.eql(u8, job.id, ""));
}

test "start: stdout and stderr share one file, non-zero code is reported" {
    const a = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tempRoot(a, io, tmp.dir);
    defer a.free(dir);
    const both = try std.fs.path.join(a, &.{ dir, "both.log" });
    defer a.free(both);
    const bad = try std.fs.path.join(a, &.{ dir, "exit.log" });
    defer a.free(bad);

    const job = try start(a, io, dir, bothStreamsArgv(), both);
    defer a.free(job.id);
    defer a.free(job.out_path);
    try testing.expectEqual(@as(i32, 0), try waitForExit(io, job.pid));

    const page = try read(a, io, both, 0, 4096);
    defer a.free(page.data);
    try testing.expect(std.mem.find(u8, page.data, "out") != null);
    try testing.expect(std.mem.find(u8, page.data, "err") != null);

    const failing = try start(a, io, dir, exitArgv(), bad);
    defer a.free(failing.id);
    defer a.free(failing.out_path);
    try testing.expectEqual(expectedExitCode(), try waitForExit(io, failing.pid));

    const empty = try read(a, io, bad, 0, 4096);
    defer a.free(empty.data);
    try testing.expectEqual(@as(usize, 0), empty.data.len);
    try testing.expect(empty.eof);
}

test "read: offsets, two pages, caps, end of file and a missing path" {
    const a = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tempRoot(a, io, tmp.dir);
    defer a.free(dir);
    const body = "0123456789abcdefghij";
    const p = try std.fs.path.join(a, &.{ dir, "body.log" });
    defer a.free(p);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = p, .data = body });

    const head = try read(a, io, p, 0, 8);
    defer a.free(head.data);
    try testing.expectEqualStrings("01234567", head.data);
    try testing.expectEqual(@as(u64, 8), head.next);
    try testing.expect(!head.eof);

    const tail = try read(a, io, p, head.next, 4096);
    defer a.free(tail.data);
    try testing.expectEqualStrings(body[8..], tail.data);
    try testing.expectEqual(@as(u64, body.len), tail.next);
    try testing.expect(tail.eof);

    const middle = try read(a, io, p, 5, 3);
    defer a.free(middle.data);
    try testing.expectEqualStrings("567", middle.data);
    try testing.expectEqual(@as(u64, 8), middle.next);
    try testing.expect(!middle.eof);

    const at_end = try read(a, io, p, body.len, 16);
    defer a.free(at_end.data);
    try testing.expectEqual(@as(usize, 0), at_end.data.len);
    try testing.expectEqual(@as(u64, body.len), at_end.next);
    try testing.expect(at_end.eof);

    const past = try read(a, io, p, 1000, 16);
    defer a.free(past.data);
    try testing.expectEqual(@as(usize, 0), past.data.len);
    try testing.expectEqual(@as(u64, 1000), past.next);
    try testing.expect(past.eof);

    const missing = try std.fs.path.join(a, &.{ dir, "not-there.log" });
    defer a.free(missing);
    try testing.expectError(error.FileNotFound, read(a, io, missing, 0, 16));

    // The caps are applied to the request, never to the file size.
    try testing.expectEqual(@as(usize, 20), pageLen(body.len, 0, 1000));
    try testing.expectEqual(@as(usize, 0), pageLen(body.len, body.len, 10));
    try testing.expectEqual(@as(usize, 10), pageLen(body.len, 10, 1000));
    try testing.expectEqual(max_read, pageLen(max_output * 2, 0, max_read * 2));
    try testing.expectEqual(@as(usize, 0), pageLen(max_output + 10, max_output, 10));
    try testing.expectEqual(@as(usize, 5), pageLen(max_output + 10, max_output - 5, 100));
    try testing.expectEqual(@as(usize, 0), pageLen(0, 0, 10));
}

test "appendCapped: the cap holds, the marker appears once" {
    const a = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tempRoot(a, io, tmp.dir);
    defer a.free(dir);
    const p = try std.fs.path.join(a, &.{ dir, "capped.log" });
    defer a.free(p);

    const limit: u64 = truncation_marker.len * 3;
    const payload_cap = limit - truncation_marker.len;
    const file = try Io.Dir.cwd().createFile(io, p, .{});
    var written: u64 = 0;
    var capped = false;
    const chunk = "0123456789abcdefghij";
    var i: usize = 0;
    while (i < 10) : (i += 1) {
        written = appendCapped(file, io, chunk, written, &capped, limit);
    }
    file.close(io);

    try testing.expect(capped);
    try testing.expectEqual(limit, written);
    const body = try Io.Dir.cwd().readFileAlloc(io, p, a, .limited(4096));
    defer a.free(body);
    try testing.expectEqual(limit, body.len);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, body, truncation_marker));
    try testing.expect(std.mem.endsWith(u8, body, truncation_marker));
    const kept = body[0..@as(usize, @intCast(payload_cap))];
    for (kept, 0..) |c, j| try testing.expectEqual(chunk[j % chunk.len], c);
}

test "kill: a long-running command stops and status reports it" {
    const a = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tempRoot(a, io, tmp.dir);
    defer a.free(dir);
    const out_path = try std.fs.path.join(a, &.{ dir, "long.log" });
    defer a.free(out_path);

    const job = try start(a, io, dir, longArgv(), out_path);
    defer a.free(job.id);
    defer a.free(job.out_path);

    // Give the child a moment to be observable, then require it to be running.
    std.Io.sleep(io, Io.Duration.fromMilliseconds(100), .awake) catch {};
    try testing.expect(isRunning(status(io, job.pid)));

    try kill(io, job.pid);
    const code = try waitForExit(io, job.pid);
    try testing.expect(code != 0);

    // Killing a finished job is a no-op, not an error.
    try kill(io, job.pid);
    try testing.expect(!isRunning(status(io, job.pid)));
    try testing.expectError(error.InvalidPid, kill(io, 0));
}

test "start: an empty argv is rejected" {
    const a = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tempRoot(a, io, tmp.dir);
    defer a.free(dir);
    const out_path = try std.fs.path.join(a, &.{ dir, "never.log" });
    defer a.free(out_path);

    try testing.expectError(error.EmptyArgv, start(a, io, dir, &.{}, out_path));
    // The file is not created, and nothing was left behind.
    try testing.expectError(error.FileNotFound, read(a, io, out_path, 0, 16));
}
