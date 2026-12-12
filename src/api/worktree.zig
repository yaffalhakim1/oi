//! List and manage git worktrees for a repository.
//!
//! A project is a git working tree; a worktree is a second checkout of the same
//! repository. Every command is an argv list run with the repository as the
//! working directory, so a path or a branch name never becomes a shell word.
//!
//! Data returned here is allocated with the allocator passed to the call and
//! is freed with the same allocator. The functions free every temporary they
//! create before they return.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const fs_path = std.fs.path;

const is_windows = builtin.os.tag == .windows;

/// Upper bound on stdout from any git invocation, in bytes: 4 MiB.
/// A worktree listing beyond this is a pathological repository.
const max_git = 4 << 20;

/// Upper bound on stderr kept for classification, in bytes: 64 KiB.
/// Git puts the diagnostic on one line; the rest is noise.
const max_stderr = 64 << 10;

/// Errors this module reports. Zig error values carry no payload, so `Failed`
/// has no message; git's stderr chooses the error tag and is then freed.
pub const Error = Allocator.Error || error{
    /// The `git` binary was not found on PATH.
    NoGit,
    /// `repo` is not inside a work tree.
    NoRepo,
    /// Git exited non-zero, or the added worktree was not in git's listing.
    Failed,
    /// Stdout exceeded `max_git`, or stderr exceeded its cap.
    TooLarge,
    /// `path` was empty, relative, or contained a NUL byte.
    BadPath,
    /// `path` already exists, so a worktree cannot be added there.
    Exists,
};

/// One registered worktree of a repository.
///
/// Every slice is allocated with the allocator that produced the value and is
/// released with that same allocator. `path` is canonical: absolute, native
/// separators, no `.` or `..` component, no trailing separator. `branch` is
/// empty for a detached HEAD and for a bare repository; `head` is empty only
/// for a bare repository.
pub const Worktree = struct {
    path: []u8,
    branch: []u8,
    head: []u8,
    bare: bool,
    detached: bool,
};

/// Lists every worktree registered for `repo`.
///
/// Returns minified JSON
/// `{"repo":"<abs>","worktrees":[{"path","branch","head","detached"}]}` owned
/// by `a`; free it with `a.free`. `repo` is echoed in canonical form: native
/// separators, no `.` or `..` component, no trailing separator. Entries keep
/// git's order, which is sorted by path. A bare entry has an empty `branch`
/// and `head`; a detached entry has an empty `branch`.
/// Errors: NoGit, NoRepo, TooLarge, Failed, OutOfMemory.
pub fn listJson(a: Allocator, io: Io, repo: []const u8) Error![]u8 {
    const root = try canonicalDir(a, io, repo);
    defer a.free(root);

    const entries = try listEntries(a, io, root);
    defer freeWorktrees(a, entries);
    return entriesJson(a, root, entries);
}

/// Adds a worktree for `repo` at `path` and returns it as JSON.
///
/// The command is `git worktree add -b <branch> <path>` when `create_branch`
/// is true, else `git worktree add <path> -- <branch>`; in the second form
/// `branch` is any commit-ish, so a raw commit id gives a detached entry, and
/// `--` keeps a commit-ish that starts with `-` out of the option parser.
/// `path` must be absolute and must not exist. The body has the shape
/// `listJson` uses and holds the single entry git registered, which reports
/// the checkout's canonical path, not the spelling the caller sent.
/// Errors: BadPath, Exists, NoGit, NoRepo, TooLarge, Failed, OutOfMemory.
pub fn add(a: Allocator, io: Io, repo: []const u8, path: []const u8, branch: []const u8, create_branch: bool) Error![]u8 {
    if (!usablePath(path)) return error.BadPath;
    if (pathExists(io, path)) return error.Exists;

    const root = try canonicalDir(a, io, repo);
    defer a.free(root);
    const wanted = try canonicalPath(a, path);
    defer a.free(wanted);

    const argv: []const []const u8 = if (create_branch)
        &.{ "git", "worktree", "add", "-b", branch, wanted }
    else
        &.{ "git", "worktree", "add", wanted, "--", branch };
    const created = try gitOk(a, io, root, argv);
    a.free(created);

    // git records the resolved real path, so the entry is looked up by the
    // path the checkout now has, not by the spelling the caller used.
    const placed = try worktreePath(a, io, wanted);
    defer a.free(placed);

    const entries = try listEntries(a, io, root);
    defer freeWorktrees(a, entries);
    const found = findByPath(entries, placed) orelse return error.Failed;
    const one = [_]Worktree{found.*};
    return entriesJson(a, root, &one);
}

/// Removes the worktree at `path` from `repo`.
///
/// Adds `--force`, which discards a modified checkout, when `force` is true.
/// `path` must be absolute and must name a checkout that exists. A path that
/// is not a worktree of `repo`, a dirty checkout, a locked worktree, or any
/// other git refusal is `Failed`.
/// Errors: BadPath, NoGit, NoRepo, TooLarge, Failed, OutOfMemory.
pub fn remove(a: Allocator, io: Io, repo: []const u8, path: []const u8, force: bool) Error!void {
    if (!usablePath(path)) return error.BadPath;

    const root = try canonicalDir(a, io, repo);
    defer a.free(root);
    const wanted = try canonicalPath(a, path);
    defer a.free(wanted);
    const placed = try worktreePath(a, io, wanted);
    defer a.free(placed);

    const argv: []const []const u8 = if (force)
        &.{ "git", "worktree", "remove", "--force", placed }
    else
        &.{ "git", "worktree", "remove", placed };
    const out = try gitOk(a, io, root, argv);
    a.free(out);
}

// ---- process ----------------------------------------------------------------

const GitOutput = struct {
    stdout: []u8,
    stderr: []u8,
    term: std.process.Child.Term,
};

fn runGit(a: Allocator, io: Io, cwd: []const u8, argv: []const []const u8) Error!GitOutput {
    const r = std.process.run(a, io, .{
        .argv = argv,
        .cwd = .{ .path = cwd },
        .stdout_limit = .limited(max_git),
        .stderr_limit = .limited(max_stderr),
    }) catch |err| switch (err) {
        error.FileNotFound => return error.NoGit,
        error.StreamTooLong => return error.TooLarge,
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.Failed,
    };
    return .{ .stdout = r.stdout, .stderr = r.stderr, .term = r.term };
}

/// Runs git and returns the owned stdout.
fn gitOk(a: Allocator, io: Io, cwd: []const u8, argv: []const []const u8) Error![]u8 {
    return finish(a, try runGit(a, io, cwd, argv));
}

/// Frees stderr on success and returns the owned stdout. On failure it frees
/// both buffers and maps stderr to a typed error.
fn finish(a: Allocator, out: GitOutput) Error![]u8 {
    if (out.term.success()) {
        a.free(out.stderr);
        return out.stdout;
    }
    defer a.free(out.stdout);
    defer a.free(out.stderr);

    if (std.ascii.findIgnoreCase(out.stderr, "not a git repository") != null) return error.NoRepo;
    return error.Failed;
}

/// True when `p` is an absolute path git can receive as one argv word.
fn usablePath(p: []const u8) bool {
    return p.len > 0 and std.mem.findScalar(u8, p, 0) == null and fs_path.isAbsolute(p);
}

/// True when anything, file or directory, already sits at `p`.
fn pathExists(io: Io, p: []const u8) bool {
    Io.Dir.cwd().access(io, p, .{}) catch return false;
    return true;
}

// ---- porcelain --------------------------------------------------------------

/// The shape a client sees on `/v1` worktree routes. `bare` stays internal: a
/// bare entry is reported as an empty branch and head.
const Wire = struct {
    path: []const u8,
    branch: []const u8,
    head: []const u8,
    detached: bool,
};

const Payload = struct {
    repo: []const u8,
    worktrees: []const Wire,
};

fn listEntries(a: Allocator, io: Io, repo: []const u8) Error![]Worktree {
    const raw = try gitOk(a, io, repo, &.{ "git", "worktree", "list", "--porcelain" });
    defer a.free(raw);
    return parsePorcelain(a, raw);
}

/// Serializes a listing. `repo` is already canonical from `canonicalDir`.
fn entriesJson(a: Allocator, repo: []const u8, entries: []const Worktree) Error![]u8 {
    const wires = try a.alloc(Wire, entries.len);
    defer a.free(wires);
    for (entries, wires) |entry, *wire| wire.* = .{
        .path = entry.path,
        .branch = entry.branch,
        .head = entry.head,
        .detached = entry.detached,
    };

    return std.json.Stringify.valueAlloc(a, Payload{ .repo = repo, .worktrees = wires }, .{});
}

/// Fields of the block being read. `path` is owned once set; `branch` and
/// `head` borrow the porcelain text until the block is flushed.
const Pending = struct {
    path: ?[]u8 = null,
    branch: []const u8 = "",
    head: []const u8 = "",
    bare: bool = false,
    detached: bool = false,
};

/// Parses `git worktree list --porcelain`: blocks separated by a blank line,
/// each led by `worktree <abs path>` and followed by `HEAD`, `branch`,
/// `detached`, `bare`, `locked` or `prunable` lines. Unknown lines are ignored
/// so a newer git cannot break the route. Slices in the result are owned by
/// `a`; free with `freeWorktrees`.
fn parsePorcelain(a: Allocator, text: []const u8) Error![]Worktree {
    var out: std.ArrayList(Worktree) = .empty;
    errdefer {
        for (out.items) |entry| freeWorktree(a, entry);
        out.deinit(a);
    }

    var block: Pending = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (line.len == 0) {
            try flushBlock(a, &out, &block);
            continue;
        }
        if (std.mem.startsWith(u8, line, "worktree ")) {
            // A header without a blank line still starts a block.
            try flushBlock(a, &out, &block);
            const header = line["worktree ".len..];
            if (header.len > 0) block.path = try canonicalPath(a, header);
            continue;
        }
        if (std.mem.startsWith(u8, line, "branch ")) {
            block.branch = shortBranch(line["branch ".len..]);
            continue;
        }
        if (std.mem.startsWith(u8, line, "HEAD ")) {
            block.head = line["HEAD ".len..];
            continue;
        }
        if (std.mem.eql(u8, line, "detached")) {
            block.detached = true;
            continue;
        }
        if (std.mem.eql(u8, line, "bare")) {
            block.bare = true;
            continue;
        }
        // `locked <reason>` and `prunable <reason>` carry no reported field.
    }
    try flushBlock(a, &out, &block);
    return out.toOwnedSlice(a);
}

fn flushBlock(a: Allocator, out: *std.ArrayList(Worktree), block: *Pending) Error!void {
    const owned = block.path orelse {
        block.* = .{}; // attributes seen before any header belong to no entry
        return;
    };
    block.path = null;
    errdefer a.free(owned);

    const branch = try a.dupe(u8, block.branch);
    errdefer a.free(branch);
    const head = try a.dupe(u8, block.head);
    errdefer a.free(head);

    try out.append(a, .{
        .path = owned,
        .branch = branch,
        .head = head,
        .bare = block.bare,
        .detached = block.detached,
    });
    block.* = .{};
}

fn freeWorktree(a: Allocator, entry: Worktree) void {
    a.free(entry.path); // free of an empty slice is a no-op in Zig
    a.free(entry.branch);
    a.free(entry.head);
}

fn freeWorktrees(a: Allocator, entries: []Worktree) void {
    for (entries) |entry| freeWorktree(a, entry);
    a.free(entries);
}

/// Drops the `refs/heads/` prefix porcelain prints, so the client reads the
/// same short name `git branch` shows. Other refs are kept verbatim.
fn shortBranch(ref: []const u8) []const u8 {
    const prefix = "refs/heads/";
    return if (std.mem.startsWith(u8, ref, prefix)) ref[prefix.len..] else ref;
}

// ---- paths ------------------------------------------------------------------

/// Resolves an existing `p` to its canonical absolute form, owned by `a`.
/// Filesystem errors pass through unchanged.
fn realPath(a: Allocator, io: Io, p: []const u8) (Io.Dir.RealPathFileError || Allocator.Error)![]u8 {
    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const n = try Io.Dir.cwd().realPathFile(io, p, &buf);
    return a.dupe(u8, buf[0..n]);
}

/// Returns the canonical absolute path of the repository directory, owned by
/// `a`. An empty `repo` and a missing directory are `NoRepo`, so a deleted
/// project does not read as a missing git binary.
fn canonicalDir(a: Allocator, io: Io, repo: []const u8) Error![]u8 {
    if (repo.len == 0) return error.NoRepo;
    return realPath(a, io, repo) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => return error.NoRepo,
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.Failed,
    };
}

/// Resolves the checkout a caller named. Git records the real path of a
/// worktree, so a path under a symlinked directory must be resolved before it
/// is compared with the listing or handed back to git.
fn worktreePath(a: Allocator, io: Io, wanted: []const u8) Error![]u8 {
    return realPath(a, io, wanted) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.Failed,
    };
}

/// Returns `raw` as a canonical path owned by `a`: native separators, no `.`
/// or `..` components, no repeated separators, and no trailing separator.
/// Git prints porcelain paths with `/` even on Windows, while a client holds
/// `C:\...`, so both sides are canonicalized before they are compared.
fn canonicalPath(a: Allocator, raw: []const u8) Error![]u8 {
    return fs_path.resolveAlloc(a, &.{raw});
}

/// Compares two canonical paths. `canonicalPath` already folds separators and
/// `.`/`..`, so only Windows ASCII case folding remains.
fn samePath(lhs: []const u8, rhs: []const u8) bool {
    return if (is_windows) std.ascii.eqlIgnoreCase(lhs, rhs) else std.mem.eql(u8, lhs, rhs);
}

fn findByPath(entries: []Worktree, p: []const u8) ?*Worktree {
    for (entries) |*entry| {
        if (samePath(entry.path, p)) return entry;
    }
    return null;
}

// ---- tests ------------------------------------------------------------------

const testing = std.testing;

test "parsePorcelain: blocks, short branches, detached, bare and locked" {
    const fixture =
        \\worktree C:/repo
        \\HEAD 1111111111111111111111111111111111111111
        \\branch refs/heads/main
        \\
        \\worktree C:/repo/wt one
        \\HEAD 2222222222222222222222222222222222222222
        \\branch refs/heads/feature/x
        \\locked in use
        \\
        \\worktree C:/repo/det
        \\HEAD 3333333333333333333333333333333333333333
        \\detached
        \\
        \\worktree C:/repo/bare.git
        \\bare
    ;
    const a = testing.allocator;
    const entries = try parsePorcelain(a, fixture);
    defer freeWorktrees(a, entries);

    try testing.expectEqual(@as(usize, 4), entries.len);

    const want_main = try canonicalPath(a, "C:/repo");
    defer a.free(want_main);
    try testing.expectEqualStrings(want_main, entries[0].path);
    try testing.expectEqualStrings("main", entries[0].branch);
    try testing.expectEqualStrings("1111111111111111111111111111111111111111", entries[0].head);
    try testing.expect(!entries[0].bare);
    try testing.expect(!entries[0].detached);

    // A path with a space stays one value; the locked line is not a field.
    const want_space = try canonicalPath(a, "C:/repo/wt one");
    defer a.free(want_space);
    try testing.expectEqualStrings(want_space, entries[1].path);
    try testing.expectEqualStrings("feature/x", entries[1].branch);
    try testing.expect(!entries[1].bare);

    try testing.expectEqualStrings("", entries[2].branch);
    try testing.expect(entries[2].detached);
    try testing.expect(!entries[2].bare);

    try testing.expectEqualStrings("", entries[3].branch);
    try testing.expectEqualStrings("", entries[3].head);
    try testing.expect(entries[3].bare);
    try testing.expect(!entries[3].detached);

    // Windows git prints `C:/...`; the API always returns native form.
    if (is_windows) {
        try testing.expect(std.mem.findScalar(u8, entries[0].path, '/') == null);
        try testing.expectEqualStrings("C:\\repo\\wt one", entries[1].path);
    } else {
        try testing.expectEqualStrings("C:/repo/wt one", entries[1].path);
    }
}

test "parsePorcelain: CRLF, trailing blank lines and bytes no header owns" {
    const a = testing.allocator;

    const crlf = try parsePorcelain(a, "worktree C:/r\r\nHEAD 12ab\r\nbranch refs/heads/m\r\n\r\n\r\n");
    defer freeWorktrees(a, crlf);
    try testing.expectEqual(@as(usize, 1), crlf.len);
    try testing.expectEqualStrings("m", crlf[0].branch);
    try testing.expectEqualStrings("12ab", crlf[0].head);

    // `bare` before the first header must not leak into the entry below it.
    const odd = try parsePorcelain(a, "bare\r\nworktree C:/x\r\n");
    defer freeWorktrees(a, odd);
    try testing.expectEqual(@as(usize, 1), odd.len);
    try testing.expect(!odd[0].bare);
    try testing.expectEqualStrings("", odd[0].branch);
    try testing.expectEqualStrings("", odd[0].head);

    const empty = try parsePorcelain(a, "");
    defer freeWorktrees(a, empty);
    try testing.expectEqual(@as(usize, 0), empty.len);
}

test "paths: canonical form, trailing separators, case, roots" {
    const a = testing.allocator;

    // Git's `C:/x` form and the client's `C:\x` form meet in canonical form.
    const canonical = try canonicalPath(a, if (is_windows) "C:/repo//wt/../wt/" else "/repo//wt/../wt/");
    defer a.free(canonical);
    try testing.expectEqualStrings(if (is_windows) "C:\\repo\\wt" else "/repo/wt", canonical);

    if (is_windows) {
        try testing.expect(samePath(canonical, "C:\\repo\\wt"));
        try testing.expect(samePath(canonical, "c:\\REPO\\WT"));
        try testing.expect(!samePath(canonical, "D:\\repo\\wt"));
        try testing.expect(!samePath(canonical, "C:\\repo\\wt-two"));
        try testing.expect(!samePath("C:\\repo", "C:\\repo-extra"));
    } else {
        try testing.expect(samePath(canonical, "/repo/wt"));
        try testing.expect(!samePath(canonical, "/repo/WT"));
        try testing.expect(!samePath(canonical, "/repo/wt-two"));
        try testing.expect(!samePath("/repo", "/repo-extra"));
    }

    // A root keeps its separator.
    const root = try canonicalPath(a, if (is_windows) "C:\\" else "/");
    defer a.free(root);
    try testing.expectEqualStrings(if (is_windows) "C:\\" else "/", root);
}

test "add and remove reject a path that is not absolute" {
    const a = testing.allocator;
    var threaded: Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = threaded.io();

    try testing.expectError(error.BadPath, add(a, io, ".", "", "b", true));
    try testing.expectError(error.BadPath, add(a, io, ".", "wt", "b", true));
    try testing.expectError(error.BadPath, add(a, io, ".", "C:wt", "b", true));
    try testing.expectError(error.BadPath, add(a, io, ".", "C:\\a\x00b", "b", false));
    try testing.expectError(error.BadPath, remove(a, io, ".", "wt", false));
    try testing.expectError(error.BadPath, remove(a, io, ".", "C:wt", true));
}

test "list, add and remove worktrees in a real repository" {
    const a = testing.allocator;
    var threaded: Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = threaded.io();

    if (!try gitAvailable(a, io)) return error.SkipZigTest;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try testRoot(a, io, tmp.dir);
    defer a.free(root);

    try testGit(a, io, root, &.{ "git", "init" });
    try testGit(a, io, root, &.{ "git", "config", "user.email", "worktree-test@example.com" });
    try testGit(a, io, root, &.{ "git", "config", "user.name", "Worktree Test" });
    try testGit(a, io, root, &.{ "git", "config", "commit.gpgsign", "false" });
    try tmp.dir.writeFile(io, .{ .sub_path = "a.txt", .data = "one\n" });
    try testGit(a, io, root, &.{ "git", "add", "a.txt" });
    try testGit(a, io, root, &.{ "git", "commit", "-m", "initial" });
    try testGit(a, io, root, &.{ "git", "branch", "-M", "main" });

    const head = try revParse(a, io, root, "HEAD");
    defer a.free(head);

    const wt1 = try fs_path.join(a, &.{ root, "wt-one" });
    defer a.free(wt1);
    const wt2 = try fs_path.join(a, &.{ root, "wt-two" });
    defer a.free(wt2);
    // A spelling that differs from git's listing must still be matched.
    const wt2_spelling = try fs_path.join(a, &.{ root, "wt-one", "..", "wt-two" });
    defer a.free(wt2_spelling);
    const gone = try fs_path.join(a, &.{ root, "wt-three" });
    defer a.free(gone);

    // A new branch and a fresh checkout.
    {
        const body = try add(a, io, root, wt1, "wt-test", true);
        defer a.free(body);
        var parsed = try std.json.parseFromSlice(std.json.Value, a, body, .{});
        defer parsed.deinit();
        try expectJsonString(parsed.value, "repo", root);
        const list = jsonArray(parsed.value, "worktrees");
        try testing.expectEqual(@as(usize, 1), list.len);
        try expectJsonString(list[0], "path", wt1);
        try expectJsonString(list[0], "branch", "wt-test");
        try expectJsonString(list[0], "head", head);
        try expectJsonBool(list[0], "detached", false);
    }
    try testing.expectError(error.Exists, add(a, io, root, wt1, "other", true));

    // A commit-ish instead of a branch detaches HEAD; the caller may spell the
    // path with `..`, and the entry still reports git's canonical path.
    {
        const body = try add(a, io, root, wt2_spelling, "HEAD", false);
        defer a.free(body);
        var parsed = try std.json.parseFromSlice(std.json.Value, a, body, .{});
        defer parsed.deinit();
        const list = jsonArray(parsed.value, "worktrees");
        try testing.expectEqual(@as(usize, 1), list.len);
        try expectJsonString(list[0], "path", wt2);
        try expectJsonString(list[0], "branch", "");
        try expectJsonString(list[0], "head", head);
        try expectJsonBool(list[0], "detached", true);
    }

    {
        const body = try listJson(a, io, root);
        defer a.free(body);
        var parsed = try std.json.parseFromSlice(std.json.Value, a, body, .{});
        defer parsed.deinit();
        try expectJsonString(parsed.value, "repo", root);
        const list = jsonArray(parsed.value, "worktrees");
        try testing.expectEqual(@as(usize, 3), list.len);

        const main = entryAt(list, root) orelse return error.TestExpectedStatus;
        try expectJsonString(main, "branch", "main");
        try expectJsonBool(main, "detached", false);
        const first = entryAt(list, wt1) orelse return error.TestExpectedStatus;
        try expectJsonString(first, "branch", "wt-test");
        const second = entryAt(list, wt2) orelse return error.TestExpectedStatus;
        try expectJsonBool(second, "detached", true);
    }

    // A modified checkout resists a plain remove and yields to --force.
    try tmp.dir.writeFile(io, .{ .sub_path = "wt-one/a.txt", .data = "two\n" });
    try testing.expectError(error.Failed, remove(a, io, root, wt1, false));
    try remove(a, io, root, wt1, true);

    try remove(a, io, root, wt2, false);
    try testing.expectError(error.Failed, remove(a, io, root, gone, false));

    {
        const body = try listJson(a, io, root);
        defer a.free(body);
        var parsed = try std.json.parseFromSlice(std.json.Value, a, body, .{});
        defer parsed.deinit();
        const list = jsonArray(parsed.value, "worktrees");
        try testing.expectEqual(@as(usize, 1), list.len);
        try testing.expect(entryAt(list, wt1) == null);
        try testing.expect(entryAt(list, wt2) == null);
        try testing.expect(entryAt(list, root) != null);
    }
}

test "listJson outside a repository reports NoRepo" {
    const a = testing.allocator;
    var threaded: Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = threaded.io();

    if (!try gitAvailable(a, io)) return error.SkipZigTest;

    // std.testing.tmpDir lives under this repository, so a "no repository"
    // probe needs a directory outside every work tree. The system temp
    // directory is the portable choice.
    const temp = (try systemTempDir(a)) orelse return error.SkipZigTest;
    defer a.free(temp);
    var random: [8]u8 = undefined;
    io.random(&random);
    const plain = try std.fmt.allocPrint(a, "{s}{c}oi-worktree-nonrepo-{x}", .{
        std.mem.trimEnd(u8, temp, "\\/"),
        fs_path.sep,
        std.mem.readInt(u64, &random, .little),
    });
    defer a.free(plain);
    try Io.Dir.createDirAbsolute(io, plain, .default_dir);
    defer Io.Dir.cwd().deleteTree(io, plain) catch {};

    try testing.expectError(error.NoRepo, listJson(a, io, plain));
    try testing.expectError(error.NoRepo, listJson(a, io, ""));
}

/// Returns the system temp directory, owned by `a`, or null when no
/// environment variable names one. `TEMP` is Windows, `TMPDIR` is POSIX.
fn systemTempDir(a: Allocator) !?[]u8 {
    for ([_][]const u8{ "TEMP", "TMP", "TMPDIR" }) |key| {
        const value = std.process.Environ.getAlloc(std.testing.environ, a, key) catch |err| switch (err) {
            error.EnvironmentVariableMissing => continue,
            else => return err,
        };
        if (value.len > 0) return value;
        a.free(value);
    }
    return null;
}

fn testRoot(a: Allocator, io: Io, dir: Io.Dir) ![]u8 {
    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const n = try dir.realPath(io, &buf);
    return a.dupe(u8, buf[0..n]);
}

/// True when `git --version` exits zero; a missing binary means the test skips.
fn gitAvailable(a: Allocator, io: Io) !bool {
    const r = std.process.run(a, io, .{
        .argv = &.{ "git", "--version" },
        .stdout_limit = .limited(4 << 10),
        .stderr_limit = .limited(4 << 10),
    }) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    defer a.free(r.stdout);
    defer a.free(r.stderr);
    return r.term.success();
}

fn testGit(a: Allocator, io: Io, cwd: []const u8, argv: []const []const u8) !void {
    const out = try gitOk(a, io, cwd, argv);
    a.free(out);
}

fn revParse(a: Allocator, io: Io, cwd: []const u8, rev: []const u8) ![]u8 {
    const raw = try gitOk(a, io, cwd, &.{ "git", "rev-parse", rev });
    defer a.free(raw);
    const id = std.mem.trim(u8, raw, " \t\r\n");
    if (id.len == 0) return error.TestExpectedStatus;
    return a.dupe(u8, id);
}

fn entryAt(list: []const std.json.Value, p: []const u8) ?std.json.Value {
    for (list) |entry| {
        const got = jsonString(entry, "path") orelse continue;
        if (std.mem.eql(u8, got, p)) return entry;
    }
    return null;
}

fn expectJsonString(v: std.json.Value, key: []const u8, want: []const u8) !void {
    try testing.expectEqualStrings(want, jsonString(v, key) orelse return error.TestExpectedStatus);
}

fn expectJsonBool(v: std.json.Value, key: []const u8, want: bool) !void {
    const got = jsonBool(v, key);
    if (got == null) return error.TestExpectedStatus;
    try testing.expectEqual(want, got.?);
}

fn jsonString(v: std.json.Value, key: []const u8) ?[]const u8 {
    const got = switch (v) {
        .object => |o| o.get(key) orelse return null,
        else => return null,
    };
    return switch (got) {
        .string => |s| s,
        else => null,
    };
}

fn jsonBool(v: std.json.Value, key: []const u8) ?bool {
    const got = switch (v) {
        .object => |o| o.get(key) orelse return null,
        else => return null,
    };
    return switch (got) {
        .bool => |b| b,
        else => null,
    };
}

fn jsonArray(v: std.json.Value, key: []const u8) []std.json.Value {
    const got = switch (v) {
        .object => |o| o.get(key) orelse return &.{},
        else => return &.{},
    };
    return switch (got) {
        .array => |arr| arr.items,
        else => &.{},
    };
}
