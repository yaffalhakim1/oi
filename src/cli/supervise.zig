//! `oi supervise`: one process that keeps the daemon up.
//!
//! `oi pair`, `oi service start` and the terminal UI start this instead of a
//! bare `oi serve`. It spawns the daemon, watches it, and starts it again when
//! it exits or stops answering. One supervisor per data directory: the lock
//! file holds its pid, and a live pid means the work is already done.
//!
//! The daemon stays the only writer of `serve.json`. This process writes
//! `supervisor.json`; a stale file is ignored once its pid is gone.

const std = @import("std");
const oi = @import("oi");
const update_versions = @import("update_versions.zig");
const daemon = oi.api.daemon;

const Allocator = std.mem.Allocator;
const Io = std.Io;

/// How often the child's port is probed.
const probe_ms = 5000;
/// Missed probes in a row before a hung child is killed.
const missed_max = 2;
/// A child that ran this long resets the restart backoff.
const healthy_ms = 30_000;
/// Grace for the daemon to answer after a spawn.
const startup_ms = 10_000;

const Options = struct { port: u16 = 0, web: bool = false, tunnel: bool = false };

/// The file the child runs: the launcher on a versioned install, else this
/// executable.
fn longLivedExe(a: Allocator, io: Io, exe: []const u8) []const u8 {
    return update_versions.launcherFor(a, io, exe) orelse exe;
}

pub fn run(k: *oi.Kernel, a: Allocator, rest: []const []const u8) !u8 {
    const io = k.io;
    var opts: Options = .{};
    for (rest, 0..) |arg, i| {
        if (std.mem.eql(u8, arg, "--port") and i + 1 < rest.len) {
            opts.port = std.fmt.parseInt(u16, rest[i + 1], 10) catch return 2;
        } else if (std.mem.eql(u8, arg, "--web")) {
            opts.web = true;
        } else if (std.mem.eql(u8, arg, "--tunnel")) {
            opts.tunnel = true;
        }
    }
    if (opts.port == 0) opts.port = 4173;

    const dir = k.cfg.data_dir;
    const lock = try std.fs.path.join(a, &.{ dir, "supervisor.json" });
    if (!claimLock(a, io, lock, opts.port)) return 0;
    defer std.Io.Dir.cwd().deleteFile(io, lock) catch {};

    const exe = try std.process.executablePathAlloc(io, a);
    // A versioned install starts the launcher, so a new child picks up the
    // version that current.txt names.
    const spawn_exe = longLivedExe(a, io, exe);
    var backoff: u32 = 0;
    var loop: std.heap.ArenaAllocator = .init(k.gpa);
    defer loop.deinit();
    var probe: std.heap.ArenaAllocator = .init(k.gpa);
    defer probe.deinit();
    var check: std.heap.ArenaAllocator = .init(k.gpa);
    defer check.deinit();

    while (true) {
        _ = loop.reset(.retain_capacity);
        const la = loop.allocator();
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(la, &.{ spawn_exe, "serve", "--port", try std.fmt.allocPrint(la, "{d}", .{opts.port}) });
        if (opts.web) try argv.append(la, "--web");
        if (opts.tunnel) try argv.append(la, "--tunnel");

        const inherit = oi.platform.clearInherit();
        const spawned = std.process.spawn(io, .{
            .argv = argv.items,
            .stdin = .ignore,
            .stdout = .ignore,
            .stderr = .ignore,
            .create_no_window = true,
        });
        oi.platform.restoreInherit(inherit);
        var child = spawned catch {
            backoff = @min(backoff + 1, 8);
            Io.sleep(io, .fromMilliseconds(@intCast(backoffMs(backoff))), .awake) catch return 0;
            continue;
        };
        const started = oi.util.monoMs(io);

        // The daemon's own record names the pid and the port it serves. The
        // port is the only liveness signal a client has, so a child that stops
        // answering is treated as gone.
        var child_pid: u32 = 0;
        var child_info: ?daemon.Info = null;
        var missed: u8 = 0;
        while (true) {
            Io.sleep(io, .fromMilliseconds(probe_ms), .awake) catch {};
            if (child_pid == 0) {
                _ = probe.reset(.retain_capacity);
                if (daemon.read(probe.allocator(), io, dir)) |info| {
                    if (info.port == opts.port) {
                        child_pid = info.pid;
                        child_info = info;
                    }
                }
            }
            const elapsed = oi.util.monoMs(io) - started;
            const alive = if (child_pid != 0) oi.platform.pidAlive(child_pid) else elapsed < startup_ms;
            if (!alive) break;
            if (elapsed < startup_ms) continue;
            // A foreign daemon on this port answers /health too; only our own
            // token proves the child still serves it.
            _ = check.reset(.retain_capacity);
            if (daemon.alive(io, opts.port) and child_info != null and daemon.ours(check.allocator(), io, child_info.?)) {
                missed = 0;
                continue;
            }
            missed += 1;
            if (missed < missed_max) continue;
            child.kill(io);
            break;
        }
        _ = child.wait(io) catch {};
        if (oi.util.monoMs(io) - started >= healthy_ms) backoff = 0;
        backoff = @min(backoff + 1, 8);
        Io.sleep(io, .fromMilliseconds(@intCast(backoffMs(backoff))), .awake) catch return 0;
    }
}

fn backoffMs(attempt: u32) u64 {
    var delay: u64 = 250;
    var i: u32 = 0;
    while (i < attempt and delay < 30_000) : (i += 1) delay *= 2;
    return @min(delay, 30_000);
}

fn readLock(a: Allocator, io: Io, path: []const u8) ?u32 {
    const data = oi.util.readFile(a, io, path, 1 << 12) orelse return null;
    const v = oi.json.parseOrNull(a, data) orelse return null;
    const pid = oi.json.int(v, "pid");
    return if (pid > 0) @intCast(pid) else null;
}

/// Claims the supervisor lock atomically. False when a live supervisor holds
/// it. A stale lock (its pid is gone) is removed and the claim retried once.
fn claimLock(a: Allocator, io: Io, path: []const u8, port: u16) bool {
    var attempt: u8 = 0;
    while (attempt < 2) : (attempt += 1) {
        const f = std.Io.Dir.cwd().createFile(io, path, .{ .exclusive = true }) catch {
            if (readLock(a, io, path)) |pid| {
                if (pid != 0 and oi.platform.pidAlive(pid)) return false;
            }
            std.Io.Dir.cwd().deleteFile(io, path) catch return false;
            continue;
        };
        defer f.close(io);
        var buf: [64]u8 = undefined;
        const body = std.fmt.bufPrint(&buf, "{{\"pid\":{d},\"port\":{d}}}", .{ oi.platform.pid(), port }) catch return false;
        f.writeStreamingAll(io, body) catch return false;
        return true;
    }
    return false;
}
