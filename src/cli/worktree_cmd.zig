//! `/worktree`: the picker rows, the add and remove pass-through, and the
//! lookup that finds the newest session in a checkout.
//!
//! The git calls live in `worktree_git.zig`, and `worktrees.zig` owns the CLI
//! wording. This module writes to the writer the session hands it, so the
//! full-screen UI prints into the transcript instead of the terminal below.
//! The UI rebuilds its picker on every key press, so `Cache` runs git once per
//! process; the session count per checkout reuses `worktrees.Resolver`, which
//! already caches one probe per session folder.

const std = @import("std");
const builtin = @import("builtin");
const oi = @import("oi");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const util = oi.util;
const worktree_git = oi.worktree_git;
const worktrees = oi.worktrees;

pub const usage =
    \\usage:
    \\  /worktree                            worktrees here: path, branch, session count
    \\  /worktree <path>                     resume the newest session that ran in that checkout
    \\  /worktree add <path> [-b <branch>]   add a checkout; -b creates the branch
    \\  /worktree remove <path> [--force]    remove a checkout; --force discards its changes
    \\
;

/// One row of the picker.
pub const Row = struct {
    /// Absolute path in git's spelling.
    path: []const u8,
    /// Short branch name; empty for a detached HEAD and for a bare entry.
    branch: []const u8,
    bare: bool,
    detached: bool,
    /// Root sessions that ran in any folder of this checkout.
    sessions: i64,
    /// The checkout that holds this process.
    current: bool,
};

pub const Probe = union(enum) {
    rows: []Row,
    /// One line: git's own words, or ours when git cannot run at all.
    failed: []const u8,
};

pub const Pick = struct {
    info: oi.Store.SessionInfo,
    /// The folder that session ran in.
    folder: []const u8,
};

/// Rows for the picker. The UI asks on every key press, so the first call
/// pays for `git worktree list` plus one cached probe per session folder and
/// the rest are free.
pub const Cache = struct {
    arena: std.heap.ArenaAllocator,
    probe: Probe = .{ .rows = &.{} },
    loaded: bool = false,

    pub fn init(gpa: Allocator) Cache {
        return .{ .arena = .init(gpa) };
    }

    pub fn deinit(c: *Cache) void {
        c.arena.deinit();
    }

    pub fn get(c: *Cache, k: *oi.Kernel) Probe {
        if (c.loaded) return c.probe;
        c.probe = probe(k, c.arena.allocator());
        c.loaded = true;
        return c.probe;
    }

    /// A checkout was added or removed; the next `get` reads them again.
    pub fn invalidate(c: *Cache) void {
        _ = c.arena.reset(.retain_capacity);
        c.probe = .{ .rows = &.{} };
        c.loaded = false;
    }
};

/// `/worktree` with no argument: one line per checkout, or the one line that
/// says why there are none.
pub fn listCmd(k: *oi.Kernel, a: Allocator, w: *Io.Writer) !void {
    switch (probe(k, a)) {
        .failed => |msg| try failedLine(k, a, w, msg),
        .rows => |rows| {
            for (rows) |r| {
                try w.print("{s}  {s}  {d} session{s}\n", .{
                    try tildePath(a, k.env, r.path),
                    branchLabel(r),
                    r.sessions,
                    if (r.sessions == 1) "" else "s",
                });
            }
            try w.writeAll("open one with /worktree <path>\n");
        },
    }
}

/// `/worktree add <path> [-b <branch>]`: the same arguments, the same git
/// call and the same messages as `oi worktree add`.
pub fn addCmd(k: *oi.Kernel, a: Allocator, w: *Io.Writer, words: []const []const u8) !void {
    var path: []const u8 = "";
    var branch: []const u8 = "";
    var i: usize = 0;
    while (i < words.len) : (i += 1) {
        const arg = words[i];
        if (std.mem.eql(u8, arg, "-b") or std.mem.eql(u8, arg, "--branch")) {
            if (i + 1 >= words.len) return badAdd(w);
            i += 1;
            branch = words[i];
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return badAdd(w);
        } else if (path.len == 0) {
            path = arg;
        } else return badAdd(w);
    }
    if (path.len == 0) return badAdd(w);

    const added = worktree_git.add(a, k.io, k.cfg.cwd, path, branch) catch |e| return w.print("{s}\n", .{gitLine(a, e)});
    switch (added) {
        .ok => |p| try w.print("added {s}\n", .{try tildePath(a, k.env, p)}),
        .failed => |msg| try w.print("{s}\n", .{msg}),
    }
}

/// `/worktree remove <path> [--force]`: as the CLI, including the refusal of
/// a folder this repository never registered.
pub fn removeCmd(k: *oi.Kernel, a: Allocator, w: *Io.Writer, words: []const []const u8) !void {
    var path: []const u8 = "";
    var force = false;
    for (words) |arg| {
        if (std.mem.eql(u8, arg, "--force") or std.mem.eql(u8, arg, "-f")) {
            force = true;
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return badRemove(w);
        } else if (path.len == 0) {
            path = arg;
        } else return badRemove(w);
    }
    if (path.len == 0) return badRemove(w);

    const removed = worktree_git.remove(a, k.io, k.cfg.cwd, path, force) catch |e| return w.print("{s}\n", .{gitLine(a, e)});
    switch (removed) {
        .ok => |p| try w.print("removed {s}\n", .{try tildePath(a, k.env, p)}),
        .unregistered => |p| try w.print("{s} is not a worktree of this repository\n", .{try tildePath(a, k.env, p)}),
        .failed => |msg| try w.print("{s}\n", .{msg}),
    }
}

/// The newest root session whose folder sits in the checkout that holds
/// `dir`. The string test keeps the git probes to the candidate folders.
pub fn latest(k: *oi.Kernel, a: Allocator, dir: []const u8) ?Pick {
    var resolver = worktrees.Resolver.init(a, k.io);
    const target = resolver.worktreeOf(dir);
    const projects = k.store.listProjects(a) catch return null;
    var best: ?Pick = null;
    for (projects) |p| {
        if (!under(p.path, target)) continue;
        if (!samePath(resolver.worktreeOf(p.path), target)) continue;
        const found = k.store.listSessionsIn(a, p.path, 1) catch continue;
        if (found.len == 0) continue;
        if (best == null or found[0].created_ns > best.?.info.created_ns) best = .{ .info = found[0], .folder = p.path };
    }
    return best;
}

/// `~/...` for a path under the profile, a copy of it otherwise. Git prints a
/// Windows path with forward slashes and the profile may use backslashes, so
/// both separators and case are ignored. Always a copy: the picker cache may
/// reset its arena while the UI still draws this label.
pub fn tildePath(a: Allocator, env: *const std.process.Environ.Map, p: []const u8) Allocator.Error![]const u8 {
    const home = std.mem.trimEnd(u8, util.homeDir(env), "/\\");
    if (home.len == 0 or p.len <= home.len) return a.dupe(u8, p);
    if (!samePath(p[0..home.len], home)) return a.dupe(u8, p);
    const rest = p[home.len..];
    if (rest[0] != '/' and rest[0] != '\\') return a.dupe(u8, p);
    return std.fmt.allocPrint(a, "~{s}", .{rest});
}

// ---- internals ---------------------------------------------------------------

fn probe(k: *oi.Kernel, a: Allocator) Probe {
    const wts = switch (worktree_git.list(a, k.io, k.cfg.cwd) catch |e| return .{ .failed = gitLine(a, e) }) {
        .ok => |v| v,
        .failed => |msg| return .{ .failed = msg },
    };
    const projects = k.store.listProjects(a) catch &.{};
    var resolver = worktrees.Resolver.init(a, k.io);
    var counts: std.StringHashMapUnmanaged(i64) = .empty;
    for (projects) |p| {
        const top = resolver.worktreeOf(p.path);
        counts.put(a, top, (counts.get(top) orelse 0) + p.sessions) catch continue;
    }
    const here = resolver.worktreeOf(k.cfg.cwd);
    var rows: std.ArrayList(Row) = .empty;
    for (wts) |wt| {
        rows.append(a, .{
            .path = wt.path,
            .branch = wt.branch,
            .bare = wt.bare,
            .detached = wt.detached,
            .sessions = counts.get(wt.path) orelse 0,
            .current = samePath(wt.path, here),
        }) catch break;
    }
    return .{ .rows = rows.items };
}

fn branchLabel(r: Row) []const u8 {
    if (r.branch.len > 0) return r.branch;
    return if (r.bare) "(bare)" else "(detached)";
}

/// One clear line when the folder is not a repository; git's own first line
/// otherwise, as the CLI prints it.
fn failedLine(k: *oi.Kernel, a: Allocator, w: *Io.Writer, msg: []const u8) !void {
    if (std.ascii.findIgnoreCase(msg, "not a git repository") != null) {
        return w.print("not a git repository: {s}\n", .{try tildePath(a, k.env, k.cfg.cwd)});
    }
    try w.print("{s}\n", .{util.firstLine(msg, 300)});
}

fn gitLine(a: Allocator, e: worktree_git.GitError) []const u8 {
    return switch (e) {
        error.NoGit => "git was not found on PATH",
        error.TooLarge => std.fmt.allocPrint(a, "git printed more than {d} MiB", .{worktree_git.max_stdout >> 20}) catch "git printed too much",
        error.OutOfMemory => "out of memory",
        else => "cannot run git",
    };
}

fn badAdd(w: *Io.Writer) !void {
    try w.writeAll("usage: /worktree add <path> [-b <branch>]\n");
}

fn badRemove(w: *Io.Writer) !void {
    try w.writeAll("usage: /worktree remove <path> [--force]\n");
}

/// True when `p` sits in `dir` or is `dir`, with the tolerances of `samePath`.
fn under(p: []const u8, dir: []const u8) bool {
    const d = std.mem.trimEnd(u8, dir, "/\\");
    if (d.len == 0 or p.len < d.len) return false;
    if (!samePath(p[0..d.len], d)) return false;
    return p.len == d.len or p[d.len] == '/' or p[d.len] == '\\';
}

/// True when two spellings name one folder. Windows git prints forward
/// slashes and the session store keeps whatever the process started with, so
/// separators and case are ignored there. worktree_git.zig keeps this test
/// private, and this module must not widen that file's API.
fn samePath(x_in: []const u8, y_in: []const u8) bool {
    const x = std.mem.trimEnd(u8, x_in, "/\\");
    const y = std.mem.trimEnd(u8, y_in, "/\\");
    if (x.len != y.len) return false;
    for (x, y) |p, q| {
        const l = if (builtin.os.tag == .windows and p == '\\') '/' else p;
        const r = if (builtin.os.tag == .windows and q == '\\') '/' else q;
        if (l == r) continue;
        if (builtin.os.tag == .windows and std.ascii.toLower(l) == std.ascii.toLower(r)) continue;
        return false;
    }
    return true;
}

// ---- tests -------------------------------------------------------------------

test "tildePath folds a path under the profile, and only that path" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env: std.process.Environ.Map = .init(a);
    try env.put("HOME", "/home/me");
    if (builtin.os.tag == .windows) {
        try env.put("USERPROFILE", "C:\\Users\\me");
        try std.testing.expectEqualStrings("~/src/app", try tildePath(a, &env, "c:/users/me/src/app"));
        try std.testing.expectEqualStrings("C:/Users/melon/app", try tildePath(a, &env, "C:/Users/melon/app"));
    } else {
        try std.testing.expectEqualStrings("~/src/app", try tildePath(a, &env, "/home/me/src/app"));
        try std.testing.expectEqualStrings("/home/melon/app", try tildePath(a, &env, "/home/melon/app"));
    }
}

test "under accepts a child folder, not a name that merely starts the same" {
    try std.testing.expect(under("/a/b", "/a/b"));
    try std.testing.expect(under("/a/b/c", "/a/b"));
    try std.testing.expect(!under("/a/bc", "/a/b"));
    if (builtin.os.tag == .windows) {
        try std.testing.expect(under("C:\\src\\app\\d", "C:/src/app"));
    }
}
