//! `oi worktree list|add|remove`, and the project grouping `oi sessions` uses.
//!
//! The git calls live in `worktree_git.zig`. This module parses the arguments,
//! prints the result, and resolves a session folder to its project. The main
//! repository of a folder is found by git itself, never by cutting a path into
//! pieces:
//!
//!   * `git rev-parse --show-toplevel` names the working tree that holds it;
//!   * `git rev-parse --git-common-dir` proves it is a repository at all;
//!   * `git worktree list --porcelain` names the main working tree.
//!
//! `Resolver` remembers the answer per folder for the life of the process, so
//! a session list of 100 rows costs one probe per folder, not one per row.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Store = @import("Store.zig");
const util = @import("util.zig");
const worktree_git = @import("worktree_git.zig");

// ---- command -----------------------------------------------------------------

/// `oi worktree ...`: the subcommand, its arguments, and the process output.
pub fn command(io: Io, cwd: []const u8, store: *Store, a: Allocator, rest: []const []const u8) u8 {
    const eql = std.mem.eql;
    const sub = if (rest.len > 0) rest[0] else "list";
    const args = if (rest.len > 0) rest[1..] else rest;
    if (eql(u8, sub, "list") or eql(u8, sub, "ls")) return listCommand(io, cwd, store, a);
    if (eql(u8, sub, "add")) return addCommand(io, cwd, a, args);
    if (eql(u8, sub, "remove") or eql(u8, sub, "rm")) return removeCommand(io, cwd, a, args);
    if (eql(u8, sub, "help") or eql(u8, sub, "-h") or eql(u8, sub, "--help")) {
        usage();
        return 0;
    }
    usage();
    return 2;
}

fn usage() void {
    std.debug.print(
        \\usage:
        \\  oi worktree list                       this repository's worktrees: path, branch, session count
        \\  oi worktree add <path> [-b <branch>]   add a checkout of this repository; -b creates the branch
        \\  oi worktree remove <path> [--force]    remove a checkout; --force discards its changes
        \\
    , .{});
}

fn listCommand(io: Io, cwd: []const u8, store: *Store, a: Allocator) u8 {
    var buf: [8192]u8 = undefined;
    var fw = Io.File.stdout().writer(io, &buf);
    const w = &fw.interface;
    defer w.flush() catch {};

    const wts = switch (worktree_git.list(a, io, cwd) catch |e| return gitError(e)) {
        .ok => |v| v,
        .failed => |msg| return notARepo(cwd, msg),
    };

    // Sessions per checkout: each root session's folder resolves to the
    // working tree that holds it, in git's spelling, so the lookup is exact.
    const projects = store.listProjects(a) catch {
        std.debug.print("oi: cannot read the session store\n", .{});
        return 1;
    };
    var resolver = Resolver.init(a, io);
    var counts: std.StringHashMapUnmanaged(i64) = .empty;
    for (projects) |p| {
        const top = resolver.worktreeOf(p.path);
        const prev = counts.get(top) orelse 0;
        counts.put(a, top, prev + p.sessions) catch {};
    }

    for (wts) |wt| {
        const n = counts.get(wt.path) orelse 0;
        const branch = if (wt.branch.len > 0) wt.branch else if (wt.bare) "(bare)" else "(detached)";
        w.print("{s}  {s}  {d} session{s}\n", .{ wt.path, branch, n, if (n == 1) "" else "s" }) catch {};
    }
    return 0;
}

fn addCommand(io: Io, cwd: []const u8, a: Allocator, args: []const []const u8) u8 {
    var path: []const u8 = "";
    var branch: []const u8 = "";
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "-b") or std.mem.eql(u8, arg, "--branch")) {
            if (i + 1 >= args.len) return badAdd();
            i += 1;
            branch = args[i];
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return badAdd();
        } else if (path.len == 0) {
            path = arg;
        } else return badAdd();
    }
    if (path.len == 0) return badAdd();

    const added = worktree_git.add(a, io, cwd, path, branch) catch |e| return gitError(e);
    switch (added) {
        // the path on stdout, so a script can use it
        .ok => |p| {
            var buf: [8192]u8 = undefined;
            var fw = Io.File.stdout().writer(io, &buf);
            fw.interface.print("{s}\n", .{p}) catch {};
            fw.interface.flush() catch {};
            return 0;
        },
        // git's own diagnostic, not one of ours
        .failed => |msg| {
            std.debug.print("oi: {s}\n", .{msg});
            return 1;
        },
    }
}

fn badAdd() u8 {
    std.debug.print("usage: oi worktree add <path> [-b <branch>]\n", .{});
    return 2;
}

fn removeCommand(io: Io, cwd: []const u8, a: Allocator, args: []const []const u8) u8 {
    var path: []const u8 = "";
    var force = false;
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--force") or std.mem.eql(u8, arg, "-f")) {
            force = true;
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return badRemove();
        } else if (path.len == 0) {
            path = arg;
        } else return badRemove();
    }
    if (path.len == 0) return badRemove();

    const removed = worktree_git.remove(a, io, cwd, path, force) catch |e| return gitError(e);
    switch (removed) {
        .ok => |p| {
            var buf: [8192]u8 = undefined;
            var fw = Io.File.stdout().writer(io, &buf);
            fw.interface.print("removed {s}\n", .{p}) catch {};
            fw.interface.flush() catch {};
            return 0;
        },
        .unregistered => |p| {
            std.debug.print("oi: {s} is not a worktree of this repository\n", .{p});
            return 1;
        },
        .failed => |msg| {
            std.debug.print("oi: {s}\n", .{msg});
            return 1;
        },
    }
}

fn badRemove() u8 {
    std.debug.print("usage: oi worktree remove <path> [--force]\n", .{});
    return 2;
}

/// One clear line when the folder is not a repository; git's first line
/// otherwise (a listing failure has nothing to print but the reason).
fn notARepo(cwd: []const u8, msg: []const u8) u8 {
    if (std.ascii.findIgnoreCase(msg, "not a git repository") != null) {
        std.debug.print("oi: not a git repository: {s}\n", .{cwd});
    } else {
        std.debug.print("oi: {s}\n", .{util.firstLine(msg, 300)});
    }
    return 1;
}

fn gitError(e: worktree_git.GitError) u8 {
    switch (e) {
        error.NoGit => std.debug.print("oi: git was not found on PATH\n", .{}),
        error.TooLarge => std.debug.print("oi: git printed more than {d} MiB\n", .{worktree_git.max_stdout >> 20}),
        error.OutOfMemory => std.debug.print("oi: out of memory\n", .{}),
        else => std.debug.print("oi: cannot run git: {s}\n", .{@errorName(e)}),
    }
    return 1;
}

// ---- project resolution ------------------------------------------------------

/// Maps a folder to the project it belongs to. A linked worktree reports the
/// main working tree of its repository, so its sessions group with the main
/// checkout. Answers are cached per folder string for the process lifetime:
/// 100 session rows in one folder run one probe, not 100.
pub const Resolver = struct {
    a: Allocator,
    io: Io,
    /// Key: the folder as the caller spelled it. Value: git's answer.
    entries: std.StringHashMapUnmanaged(Found) = .empty,
    /// Git processes started so far. Tests read it to prove the cache works.
    git_calls: usize = 0,

    const Found = struct {
        /// The working tree that holds the folder, in git's spelling.
        toplevel: []const u8,
        /// The main working tree of its repository, or the folder itself.
        project: []const u8,
    };

    pub fn init(a: Allocator, io: Io) Resolver {
        return .{ .a = a, .io = io };
    }

    /// The project a session folder belongs to.
    pub fn projectOf(r: *Resolver, dir: []const u8) []const u8 {
        return r.lookup(dir).project;
    }

    /// The working tree that holds a session folder.
    pub fn worktreeOf(r: *Resolver, dir: []const u8) []const u8 {
        return r.lookup(dir).toplevel;
    }

    fn lookup(r: *Resolver, dir: []const u8) Found {
        if (r.entries.get(dir)) |f| return f;
        const f = r.probe(dir);
        // the map outlives the caller's string, so it keeps its own copy
        const key = r.a.dupe(u8, dir) catch return f;
        r.entries.put(r.a, key, f) catch {};
        return f;
    }

    /// Runs git only on a cache miss. A folder outside every repository, or a
    /// machine without git, is its own project.
    fn probe(r: *Resolver, dir: []const u8) Found {
        const plain: Found = .{ .toplevel = dir, .project = dir };
        if (dir.len == 0) return plain;

        const top = r.run(dir, &.{ "git", "rev-parse", "--show-toplevel" }) orelse return plain;
        if (top.len == 0) return plain;
        const common = r.run(dir, &.{ "git", "rev-parse", "--git-common-dir" }) orelse return plain;
        if (common.len == 0) return plain;
        const listing = r.run(dir, &.{ "git", "worktree", "list", "--porcelain" }) orelse return plain;
        const main = firstPath(listing) orelse return plain;
        return .{ .toplevel = top, .project = main };
    }

    fn run(r: *Resolver, dir: []const u8, argv: []const []const u8) ?[]const u8 {
        r.git_calls += 1;
        return worktree_git.probe(r.a, r.io, dir, argv) catch null;
    }
};

fn firstPath(porcelain: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, porcelain, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (std.mem.startsWith(u8, line, "worktree ")) {
            const p = std.mem.trimEnd(u8, line["worktree ".len..], "\r");
            return if (p.len > 0) p else null;
        }
    }
    return null;
}

// ---- tests -------------------------------------------------------------------

fn testGit(a: Allocator, io: Io, cwd: []const u8, argv: []const []const u8) !void {
    const r = std.process.run(a, io, .{
        .argv = argv,
        .cwd = .{ .path = cwd },
        .stdout_limit = .limited(4 << 10),
        .stderr_limit = .limited(4 << 10),
    }) catch |e| switch (e) {
        error.FileNotFound => return error.SkipZigTest,
        else => return e,
    };
    defer a.free(r.stdout);
    defer a.free(r.stderr);
    if (!r.term.success()) return error.TestGitFailed;
}

test "Resolver probes each folder once and maps a worktree to its main repository" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: Io.Threaded = .init(t.allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    if (!try gitAvailable(a, io)) return error.SkipZigTest;

    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    try testGit(a, io, root, &.{ "git", "init", "-q" });
    try testGit(a, io, root, &.{ "git", "-c", "user.email=e2e@example.com", "-c", "user.name=e2e", "commit", "-q", "--allow-empty", "-m", "base" });

    const wt = try util.join(a, &.{ root, "linked" });
    try testGit(a, io, root, &.{ "git", "worktree", "add", "-q", "-b", "fix", wt });

    var resolver = Resolver.init(a, io);
    const main = resolver.projectOf(root);
    const linked = resolver.projectOf(wt);
    try t.expectEqualStrings(main, linked);

    // git's own spelling of the link, not the spelling this test built
    const top = try std.process.run(a, io, .{
        .argv = &.{ "git", "rev-parse", "--show-toplevel" },
        .cwd = .{ .path = wt },
        .stdout_limit = .limited(4 << 10),
        .stderr_limit = .limited(4 << 10),
    });
    try t.expect(top.term.success());
    try t.expectEqualStrings(util.trimSpace(top.stdout), resolver.worktreeOf(wt));

    // cached: another 100 questions start no git process
    const calls = resolver.git_calls;
    try t.expect(calls > 0 and calls <= 6);
    for (0..100) |_| {
        try t.expectEqualStrings(main, resolver.projectOf(root));
        try t.expectEqualStrings(main, resolver.projectOf(wt));
    }
    try t.expectEqual(calls, resolver.git_calls);
}

fn gitAvailable(a: Allocator, io: Io) !bool {
    const r = std.process.run(a, io, .{
        .argv = &.{ "git", "--version" },
        .stdout_limit = .limited(4 << 10),
        .stderr_limit = .limited(4 << 10),
    }) catch |e| switch (e) {
        error.FileNotFound => return false,
        else => return e,
    };
    defer a.free(r.stdout);
    defer a.free(r.stderr);
    return r.term.success();
}
