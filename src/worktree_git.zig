//! The git side of worktrees: `git worktree list|add|remove` as argv lists,
//! and the porcelain parser. Nothing here prints or parses CLI arguments.
//!
//! A non-zero git exit is not a Zig error: its stderr travels in the result,
//! so the caller can print git's own words instead of inventing a message.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const util = @import("util.zig");

/// Upper bound on stdout from one git command, in bytes: 4 MiB.
pub const max_stdout = 4 << 20;
/// Upper bound on stderr kept for the message, in bytes: 64 KiB.
const max_stderr = 64 << 10;

/// One registered worktree. Slices belong to the allocator that produced the
/// listing and live as long as it does.
pub const Worktree = struct {
    /// Absolute path as git spells it.
    path: []const u8,
    /// Short branch name; empty for a detached HEAD and for a bare entry.
    branch: []const u8,
    detached: bool,
    /// A bare repository has no checkout, so no branch and no folder.
    bare: bool,
};

/// The result of `git worktree list --porcelain`.
pub const Listing = union(enum) {
    ok: []const Worktree,
    /// Git exited non-zero; this is its stderr, trimmed.
    failed: []const u8,
};

/// The result of `git worktree add`.
pub const Added = union(enum) {
    /// The path git registered, not the spelling the caller used.
    ok: []const u8,
    /// Git exited non-zero; this is its stderr, trimmed.
    failed: []const u8,
};

/// The result of `git worktree remove`.
pub const Removed = union(enum) {
    ok: []const u8,
    /// The path is not a worktree this repository knows.
    unregistered: []const u8,
    /// Git exited non-zero; this is its stderr, trimmed.
    failed: []const u8,
};

/// Errors from starting git. A non-zero exit is not an error here.
pub const GitError = error{ NoGit, RunFailed, OutOfMemory, TooLarge };

// ---- operations --------------------------------------------------------------

/// Lists every checkout git registered for the repository that holds `cwd`.
pub fn list(a: Allocator, io: Io, cwd: []const u8) GitError!Listing {
    const r = try git(a, io, cwd, &.{ "git", "worktree", "list", "--porcelain" });
    if (!r.ok) return .{ .failed = util.trimSpace(r.err) };
    return .{ .ok = try parsePorcelain(a, r.out) };
}

/// Runs `git worktree add`. `raw_path` is relative to `cwd` or absolute.
/// `branch` empty lets git name the new branch; otherwise `-b branch` runs.
pub fn add(a: Allocator, io: Io, cwd: []const u8, raw_path: []const u8, branch: []const u8) (GitError || Allocator.Error)!Added {
    const path = try absolute(a, cwd, raw_path);
    const argv: []const []const u8 = if (branch.len > 0)
        &.{ "git", "worktree", "add", "-b", branch, path }
    else
        &.{ "git", "worktree", "add", path };
    const r = try git(a, io, cwd, argv);
    if (!r.ok) return .{ .failed = util.trimSpace(r.err) };

    // report the path git recorded, not the spelling the caller sent
    const top = try git(a, io, path, &.{ "git", "rev-parse", "--show-toplevel" });
    const reported = if (top.ok) util.trimSpace(top.out) else "";
    return .{ .ok = if (reported.len > 0) reported else path };
}

/// Runs `git worktree remove` for a checkout this repository registered.
/// A path that is not registered is refused before git runs, so a plain
/// folder, a file, or another repository's checkout is never touched.
pub fn remove(a: Allocator, io: Io, cwd: []const u8, raw_path: []const u8, force: bool) (GitError || Allocator.Error)!Removed {
    const path = try absolute(a, cwd, raw_path);
    const wts = switch (try list(a, io, cwd)) {
        .ok => |v| v,
        .failed => |msg| return .{ .failed = msg },
    };
    const found = findByPath(wts, path) orelse return .{ .unregistered = path };

    const argv: []const []const u8 = if (force)
        &.{ "git", "worktree", "remove", "--force", found.path }
    else
        &.{ "git", "worktree", "remove", found.path };
    const r = try git(a, io, cwd, argv);
    if (!r.ok) return .{ .failed = util.trimSpace(r.err) };
    return .{ .ok = found.path };
}

/// Runs git and returns trimmed stdout, or null when git is missing or exits
/// non-zero. For probes that have no message of their own.
pub fn probe(a: Allocator, io: Io, cwd: []const u8, argv: []const []const u8) GitError!?[]const u8 {
    const r = try git(a, io, cwd, argv);
    if (!r.ok) return null;
    return util.trimSpace(r.out);
}

fn findByPath(wts: []const Worktree, path: []const u8) ?Worktree {
    for (wts) |wt| if (samePath(wt.path, path)) return wt;
    return null;
}

fn absolute(a: Allocator, cwd: []const u8, raw: []const u8) Allocator.Error![]const u8 {
    const t = util.trimSpace(raw);
    if (std.fs.path.isAbsolute(t)) return std.fs.path.resolve(a, &.{t});
    return std.fs.path.resolve(a, &.{ cwd, t });
}

// ---- porcelain ---------------------------------------------------------------

/// Parses `git worktree list --porcelain`: blocks separated by a blank line,
/// each led by `worktree <path>`, with `branch`, `detached`, `bare`, `locked`
/// and `prunable` lines after it. Unknown lines are ignored. Slices borrow
/// `text`, which must outlive the result.
fn parsePorcelain(a: Allocator, text: []const u8) Allocator.Error![]const Worktree {
    var out: std.ArrayList(Worktree) = .empty;
    var cur: ?Worktree = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (line.len == 0) {
            if (cur) |wt| try out.append(a, wt);
            cur = null;
            continue;
        }
        if (std.mem.startsWith(u8, line, "worktree ")) {
            if (cur) |wt| try out.append(a, wt);
            cur = .{ .path = line["worktree ".len..], .branch = "", .detached = false, .bare = false };
            continue;
        }
        const wt = if (cur) |*w| w else continue;
        if (std.mem.startsWith(u8, line, "branch ")) {
            wt.branch = shortBranch(line["branch ".len..]);
        } else if (std.mem.eql(u8, line, "detached")) {
            wt.detached = true;
        } else if (std.mem.eql(u8, line, "bare")) {
            wt.bare = true;
        }
    }
    if (cur) |wt| try out.append(a, wt);
    return out.toOwnedSlice(a);
}

fn shortBranch(ref: []const u8) []const u8 {
    const prefix = "refs/heads/";
    return if (std.mem.startsWith(u8, ref, prefix)) ref[prefix.len..] else ref;
}

/// True when two spellings name the same folder. On Windows git and the
/// shell disagree about separators and case; a trailing separator means
/// nothing on either.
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

// ---- process -----------------------------------------------------------------

const Raw = struct {
    out: []const u8,
    err: []const u8,
    ok: bool,
};

/// Runs git in `cwd` with an argv list. Buffers are owned by `a`.
fn git(a: Allocator, io: Io, cwd: []const u8, argv: []const []const u8) GitError!Raw {
    const r = std.process.run(a, io, .{
        .argv = argv,
        .cwd = .{ .path = cwd },
        .stdout_limit = .limited(max_stdout),
        .stderr_limit = .limited(max_stderr),
    }) catch |e| switch (e) {
        error.FileNotFound => return error.NoGit,
        error.StreamTooLong => return error.TooLarge,
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.RunFailed,
    };
    return .{ .out = r.stdout, .err = r.stderr, .ok = r.term.success() };
}

// ---- tests -------------------------------------------------------------------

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

/// A repository with one empty commit, so worktree commands have a base.
fn testRepo(a: Allocator, io: Io, root: []const u8) !void {
    try testGit(a, io, root, &.{ "git", "init", "-q" });
    try testGit(a, io, root, &.{ "git", "-c", "user.email=e2e@example.com", "-c", "user.name=e2e", "commit", "-q", "--allow-empty", "-m", "base" });
}

test "parsePorcelain reads paths, short branches and detached entries" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const text =
        \\worktree /src/app
        \\HEAD 1111111
        \\branch refs/heads/main
        \\
        \\worktree /src/app-fix
        \\HEAD 2222222
        \\branch refs/heads/fix-login
        \\locked on a slow disk
        \\
        \\worktree /src/app-old
        \\HEAD 3333333
        \\detached
        \\
        \\worktree /src/bare
        \\bare
    ;
    const wts = try parsePorcelain(a, text);
    try std.testing.expectEqual(@as(usize, 4), wts.len);
    try std.testing.expectEqualStrings("/src/app", wts[0].path);
    try std.testing.expectEqualStrings("main", wts[0].branch);
    try std.testing.expect(!wts[0].detached);
    try std.testing.expectEqualStrings("/src/app-fix", wts[1].path);
    try std.testing.expectEqualStrings("fix-login", wts[1].branch);
    try std.testing.expectEqualStrings("/src/app-old", wts[2].path);
    try std.testing.expectEqualStrings("", wts[2].branch);
    try std.testing.expect(wts[2].detached);
    try std.testing.expectEqualStrings("/src/bare", wts[3].path);
    try std.testing.expectEqualStrings("", wts[3].branch);
    try std.testing.expect(wts[3].bare);
    try std.testing.expect(!wts[0].bare);
}

test "samePath ignores separators, a trailing separator, and Windows case" {
    try std.testing.expect(samePath("/a/b/", "/a/b"));
    try std.testing.expect(!samePath("/a/b", "/a/c"));
    try std.testing.expect(!samePath("/a/b", "/a"));
    if (builtin.os.tag == .windows) {
        try std.testing.expect(samePath("C:\\src\\app", "C:/src/app"));
        try std.testing.expect(samePath("c:\\src\\app", "C:/src/app"));
    }
}

test "add, list and remove a worktree" {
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
    try testRepo(a, io, root);

    const wt = try util.join(a, &.{ root, "wt-fix" });
    switch (try add(a, io, root, wt, "fix-login")) {
        .ok => |p| try t.expect(samePath(wt, p)),
        .failed => |msg| {
            std.debug.print("\ngit: {s}\n", .{msg});
            return error.TestUnexpectedResult;
        },
    }

    const wts = switch (try list(a, io, root)) {
        .ok => |v| v,
        .failed => |msg| {
            std.debug.print("\ngit: {s}\n", .{msg});
            return error.TestUnexpectedResult;
        },
    };
    try t.expectEqual(@as(usize, 2), wts.len);
    const made = findByPath(wts, wt) orelse return error.TestUnexpectedResult;
    try t.expectEqualStrings("fix-login", made.branch);

    // a modified checkout resists a plain remove and yields to --force
    try tmp.dir.writeFile(io, .{ .sub_path = "wt-fix/untracked.txt", .data = "x\n" });
    switch (try remove(a, io, root, wt, false)) {
        .failed => |msg| try t.expect(std.mem.find(u8, msg, "modified or untracked") != null),
        else => return error.TestUnexpectedResult,
    }
    switch (try remove(a, io, root, wt, true)) {
        .ok => {},
        else => return error.TestUnexpectedResult,
    }
    try t.expectError(error.FileNotFound, Io.Dir.cwd().access(io, wt, .{}));

    // a path this repository never registered is refused, not deleted
    const plain = try util.join(a, &.{ root, "plain" });
    try util.writeFile(io, try util.join(a, &.{ plain, "keep.txt" }), "keep\n");
    switch (try remove(a, io, root, plain, false)) {
        .unregistered => |p| try t.expectEqualStrings(plain, p),
        else => return error.TestUnexpectedResult,
    }
    try Io.Dir.cwd().access(io, plain, .{});
}
