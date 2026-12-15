//! Read repository state by calling the `git` binary.
//!
//! This module is a thin wrapper: it never parses a repository itself and
//! never builds a shell string. Every command is an argv list run in `cwd`,
//! so a path or revision cannot become a shell word.
//!
//! Parsing is separate from process running. `parseStatus` and `parseBranches`
//! take fixture text directly, which is why the tests can cover record types
//! that are awkward to fabricate with real git.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const util = @import("../util.zig");

/// Upper bound on stdout from any git invocation, in bytes: 16 MiB.
/// A status listing or branch list beyond this is a pathological repository,
/// and a patch beyond this is too large to send to a browser.
const max_git = 16 << 20;

/// Upper bound on a returned patch, in bytes: 8 MiB.
/// `git diff` may produce more than this; the caller gets error.TooLarge
/// instead of a body it cannot deliver.
const max_patch = 8 << 20;

/// Upper bound on stderr kept for classification, in bytes: 64 KiB.
/// Git puts the diagnostic on one line; the rest is noise.
const max_stderr = 1 << 16;

/// Largest accepted unified-context value, in lines: 10.
const max_context: u8 = 10;

/// The diff view a client asked for.
pub const Mode = enum {
    /// Unstaged changes: `git diff`.
    working,
    /// Staged changes: `git diff --cached`.
    staged,
    /// Changes on the branch since `base`, or since the merge base with the
    /// upstream branch when `base` is empty.
    branch,
};

/// Errors this module reports. Zig error values carry no payload, so `Failed`
/// has no message; git's stderr chooses the error tag and is then freed.
pub const Error = error{
    /// Output exceeded `max_git` or a patch exceeded `max_patch`.
    TooLarge,
    /// The `git` binary was not found on PATH.
    NoGit,
    /// `cwd` is not inside a work tree.
    NoRepo,
    /// Branch mode was requested with no base and HEAD has no upstream.
    NoBase,
    /// `init` found an existing `.git` entry.
    AlreadyRepo,
    /// Git ran but exited non-zero, or the process could not start.
    Failed,
    OutOfMemory,
};

const FileStatus = struct {
    path: []const u8,
    status: []const u8,
};

const RepoStatus = struct {
    branch: []const u8,
    ahead: u64,
    behind: u64,
    files: []FileStatus,
};

const Branch = struct {
    name: []const u8,
    upstream: []const u8,
    ahead: u64,
    behind: u64,
};

const GitOutput = struct {
    stdout: []u8,
    stderr: []u8,
    term: std.process.Child.Term,
};

/// Reports the working tree summary for `cwd`.
/// Returns minified JSON `{"cwd","branch","clean","ahead","behind","files"}`
/// owned by `a`; each file has `{"path","status"}` where status is the
/// two-letter porcelain code, or "??" for an untracked file.
/// Errors: NoGit, NoRepo, TooLarge, Failed, OutOfMemory.
pub fn statusJson(a: Allocator, io: Io, cwd: []const u8) Error![]u8 {
    const raw = try finish(a, try runGit(
        a,
        io,
        cwd,
        &.{ "git", "status", "--porcelain=v2", "--branch", "--untracked-files=normal" },
        max_git,
    ), false);
    defer a.free(raw);

    const st = try parseStatus(a, raw);
    defer a.free(st.files);

    const payload = struct {
        cwd: []const u8,
        branch: []const u8,
        clean: bool,
        ahead: u64,
        behind: u64,
        files: []const FileStatus,
    }{
        .cwd = cwd,
        .branch = st.branch,
        .clean = st.files.len == 0,
        .ahead = st.ahead,
        .behind = st.behind,
        .files = st.files,
    };
    return std.json.Stringify.valueAlloc(a, payload, .{});
}

/// Returns the unified patch for `mode` in `cwd`, owned by `a`.
/// `context` is clamped to 0..=10. An empty patch is an empty slice, not an
/// error. `base` is a revision name used by `.branch`; an empty value means
/// "merge base with @{upstream}" and returns error.NoBase when there is no
/// upstream. Output over `max_patch` is error.TooLarge.
/// Errors: NoGit, NoRepo, NoBase, TooLarge, Failed, OutOfMemory.
pub fn diff(a: Allocator, io: Io, cwd: []const u8, mode: Mode, base: []const u8, context: u8) Error![]u8 {
    const ctx = clampContext(context);
    var ctx_buf: [24]u8 = undefined;
    const ctx_arg = std.fmt.bufPrint(&ctx_buf, "--unified={d}", .{ctx}) catch return error.Failed;

    var base_arg: ?[]u8 = null;
    defer if (base_arg) |b| a.free(b);

    const argv: []const []const u8 = switch (mode) {
        .working => &.{ "git", "diff", "--no-color", ctx_arg },
        .staged => &.{ "git", "diff", "--cached", "--no-color", ctx_arg },
        .branch => blk: {
            const spec = try branchBaseSpec(a, io, cwd, base);
            base_arg = spec;
            break :blk &.{ "git", "diff", "--no-color", ctx_arg, "--end-of-options", spec };
        },
    };

    const out = try finish(a, try runGit(a, io, cwd, argv, max_git), false);
    if (out.len > max_patch) {
        a.free(out);
        return error.TooLarge;
    }
    return out;
}

/// Lists local branches for `cwd`.
/// Returns minified JSON `{"current","branches":[{"name","upstream","ahead",
/// "behind"}]}` owned by `a`.
/// Errors: NoGit, NoRepo, TooLarge, Failed, OutOfMemory.
pub fn branchesJson(a: Allocator, io: Io, cwd: []const u8) Error![]u8 {
    const raw = try finish(a, try runGit(
        a,
        io,
        cwd,
        &.{ "git", "branch", "--no-color", "--format=%(refname:short)%09%(upstream:short)%09%(upstream:track)" },
        max_git,
    ), false);
    defer a.free(raw);

    const branches = try parseBranches(a, raw);
    defer a.free(branches);

    const current = try currentBranch(a, io, cwd);
    defer a.free(current);

    const payload = struct {
        current: []const u8,
        branches: []const Branch,
    }{
        .current = current,
        .branches = branches,
    };
    return std.json.Stringify.valueAlloc(a, payload, .{});
}

/// Creates a repository in `cwd`.
/// Errors: AlreadyRepo when `.git` exists, NoGit when the binary is missing,
/// Failed on any non-zero exit, OutOfMemory.
pub fn init(a: Allocator, io: Io, cwd: []const u8) Error!void {
    const dot_git = try std.fs.path.join(a, &.{ cwd, ".git" });
    defer a.free(dot_git);

    if (Io.Dir.cwd().access(io, dot_git, .{})) |_| {
        return error.AlreadyRepo;
    } else |err| switch (err) {
        error.FileNotFound => {},
        else => return error.Failed,
    }

    const out = try finish(a, try runGit(a, io, cwd, &.{ "git", "init" }, max_git), false);
    a.free(out);
}

fn runGit(
    a: Allocator,
    io: Io,
    cwd: []const u8,
    argv: []const []const u8,
    stdout_limit: usize,
) Error!GitOutput {
    const r = std.process.run(a, io, .{
        .argv = argv,
        .cwd = .{ .path = cwd },
        .stdout_limit = .limited(stdout_limit),
        .stderr_limit = .limited(max_stderr),
    }) catch |err| switch (err) {
        error.FileNotFound => return error.NoGit,
        error.StreamTooLong => return error.TooLarge,
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.Failed,
    };
    return .{ .stdout = r.stdout, .stderr = r.stderr, .term = r.term };
}

/// Clamps a requested unified-context line count to `max_context`.
fn clampContext(context: u8) u8 {
    return @min(context, max_context);
}

/// Frees stderr on success and returns the owned stdout. On failure it frees
/// both buffers and maps stderr to a typed error.
fn finish(a: Allocator, out: GitOutput, upstream_means_nobase: bool) Error![]u8 {
    if (out.term.success()) {
        a.free(out.stderr);
        return out.stdout;
    }
    defer a.free(out.stdout);
    defer a.free(out.stderr);

    if (std.ascii.findIgnoreCase(out.stderr, "not a git repository") != null) return error.NoRepo;
    if (upstream_means_nobase and std.ascii.findIgnoreCase(out.stderr, "upstream") != null) return error.NoBase;
    return error.Failed;
}

/// Returns `base...HEAD` for an explicit base, else the resolved merge base.
/// The returned slice is owned by `a`.
fn branchBaseSpec(a: Allocator, io: Io, cwd: []const u8, base: []const u8) Error![]u8 {
    if (base.len > 0) return std.fmt.allocPrint(a, "{s}...HEAD", .{base});

    const raw = try finish(a, try runGit(
        a,
        io,
        cwd,
        &.{ "git", "merge-base", "HEAD", "@{upstream}" },
        max_git,
    ), true);
    defer a.free(raw);

    const sha = std.mem.trim(u8, raw, " \t\r\n");
    if (sha.len == 0) return error.NoBase;
    return std.fmt.allocPrint(a, "{s}...HEAD", .{sha});
}

/// Resolves the current branch name for `branchesJson`, owned by `a`.
/// `rev-parse` fails on an unborn HEAD, so a repository with no commits falls
/// back to `symbolic-ref`, which names the branch HEAD points at.
fn currentBranch(a: Allocator, io: Io, cwd: []const u8) Error![]u8 {
    const raw = finish(a, try runGit(
        a,
        io,
        cwd,
        &.{ "git", "rev-parse", "--abbrev-ref", "HEAD" },
        max_git,
    ), false) catch |err| switch (err) {
        error.Failed => return currentBranchSymbolic(a, io, cwd),
        else => return err,
    };
    defer a.free(raw);

    const name = std.mem.trim(u8, raw, " \t\r\n");
    if (name.len == 0) return error.Failed;
    return a.dupe(u8, name);
}

fn currentBranchSymbolic(a: Allocator, io: Io, cwd: []const u8) Error![]u8 {
    const raw = try finish(a, try runGit(
        a,
        io,
        cwd,
        &.{ "git", "symbolic-ref", "--short", "HEAD" },
        max_git,
    ), false);
    defer a.free(raw);

    const name = std.mem.trim(u8, raw, " \t\r\n");
    if (name.len == 0) return error.Failed;
    return a.dupe(u8, name);
}

/// Parses porcelain v2 text. Slices in the result borrow `text`; `files` is
/// owned by `a`. Unknown records are skipped so a future git version cannot
/// break the route.
fn parseStatus(a: Allocator, text: []const u8) Error!RepoStatus {
    var branch: []const u8 = "";
    var ahead: u64 = 0;
    var behind: u64 = 0;

    var files: std.ArrayList(FileStatus) = .empty;
    errdefer files.deinit(a);

    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (line.len == 0) continue;

        if (std.mem.startsWith(u8, line, "# branch.head ")) {
            branch = line["# branch.head ".len..];
            continue;
        }
        if (std.mem.startsWith(u8, line, "# branch.ab ")) {
            parseAheadBehind(line["# branch.ab ".len..], &ahead, &behind);
            continue;
        }
        if (std.mem.startsWith(u8, line, "? ")) {
            if (line.len > 2) try files.append(a, .{ .path = line[2..], .status = "??" });
            continue;
        }
        if (line.len < 4 or line[1] != ' ') continue;

        const kind = line[0];
        if (kind != '1' and kind != '2' and kind != 'u') continue;
        const status = line[2..4];
        const path = switch (kind) {
            '1' => fieldAt(line, 8),
            '2' => blk: {
                const rest = fieldAt(line, 9) orelse continue;
                const tab = std.mem.findScalar(u8, rest, '\t') orelse rest.len;
                break :blk rest[0..tab];
            },
            'u' => fieldAt(line, 10),
            else => null,
        } orelse continue;
        if (path.len == 0) continue;
        try files.append(a, .{ .path = path, .status = status });
    }

    return .{
        .branch = branch,
        .ahead = ahead,
        .behind = behind,
        .files = try files.toOwnedSlice(a),
    };
}

/// Returns the rest of `line` after `index` space separators, so a path that
/// contains spaces stays intact.
fn fieldAt(line: []const u8, index: usize) ?[]const u8 {
    var start: usize = 0;
    var i: usize = 0;
    while (i < index) : (i += 1) {
        const sp = std.mem.findScalarPos(u8, line, start, ' ') orelse return null;
        start = sp + 1;
    }
    if (start > line.len) return null;
    return line[start..];
}

/// Reads `+A` and `-B` from a `# branch.ab` value. Invalid values stay zero.
fn parseAheadBehind(text: []const u8, ahead: *u64, behind: *u64) void {
    var tokens = std.mem.tokenizeScalar(u8, text, ' ');
    while (tokens.next()) |tok| {
        if (tok.len < 2) continue;
        const n = std.fmt.parseUnsigned(u64, tok[1..], 10) catch continue;
        switch (tok[0]) {
            '+' => ahead.* = n,
            '-' => behind.* = n,
            else => {},
        }
    }
}

/// Parses `git branch --format=...` output. Slices in the result borrow
/// `text`; the returned slice is owned by `a`.
fn parseBranches(a: Allocator, text: []const u8) Error![]Branch {
    var out: std.ArrayList(Branch) = .empty;
    errdefer out.deinit(a);

    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (line.len == 0) continue;

        var fields = std.mem.splitScalar(u8, line, '\t');
        const name = fields.next() orelse continue;
        if (name.len == 0) continue;
        const upstream = fields.next() orelse "";
        const track = fields.next() orelse "";

        var ahead: u64 = 0;
        var behind: u64 = 0;
        parseTrack(track, &ahead, &behind);
        try out.append(a, .{
            .name = name,
            .upstream = upstream,
            .ahead = ahead,
            .behind = behind,
        });
    }
    return out.toOwnedSlice(a);
}

/// Reads `[ahead N]`, `[behind N]`, `[ahead N, behind M]` and `[gone]`.
fn parseTrack(text: []const u8, ahead: *u64, behind: *u64) void {
    var tokens = std.mem.tokenizeAny(u8, text, "[] ,");
    while (tokens.next()) |tok| {
        if (std.mem.eql(u8, tok, "ahead")) {
            const n = tokens.next() orelse continue;
            ahead.* = std.fmt.parseUnsigned(u64, n, 10) catch continue;
        } else if (std.mem.eql(u8, tok, "behind")) {
            const n = tokens.next() orelse continue;
            behind.* = std.fmt.parseUnsigned(u64, n, 10) catch continue;
        }
    }
}

// ---- tests ------------------------------------------------------------------

const testing = std.testing;

test "parseStatus: normal change, rename, unmerged, untracked, ahead/behind" {
    const fixture = "# branch.oid 1111111111111111111111111111111111111111\n" ++
        "# branch.head main\n" ++
        "# branch.upstream origin/main\n" ++
        "# branch.ab +2 -3\n" ++
        "1 .M N... 100644 100644 100644 aaaaaaa bbbbbbb src/a file.zig\n" ++
        "2 R. N... 100644 100644 100644 aaaaaaa bbbbbbb R100 new name.txt\told name.txt\n" ++
        "u UU N... 100644 100644 100644 100644 aaaaaaa bbbbbbb ccccccc conflict.txt\n" ++
        "? notes.txt\n";
    const a = testing.allocator;
    const st = try parseStatus(a, fixture);
    defer a.free(st.files);

    try testing.expectEqualStrings("main", st.branch);
    try testing.expectEqual(@as(u64, 2), st.ahead);
    try testing.expectEqual(@as(u64, 3), st.behind);
    try testing.expectEqual(@as(usize, 4), st.files.len);

    try testing.expectEqualStrings("src/a file.zig", st.files[0].path);
    try testing.expectEqualStrings(".M", st.files[0].status);

    try testing.expectEqualStrings("new name.txt", st.files[1].path);
    try testing.expectEqualStrings("R.", st.files[1].status);

    try testing.expectEqualStrings("conflict.txt", st.files[2].path);
    try testing.expectEqualStrings("UU", st.files[2].status);

    try testing.expectEqualStrings("notes.txt", st.files[3].path);
    try testing.expectEqualStrings("??", st.files[3].status);
}

test "parseStatus: detached head keeps git's label" {
    const fixture =
        \\# branch.oid 2222222222222222222222222222222222222222
        \\# branch.head (detached)
        \\# branch.ab +0 -7
    ;
    const a = testing.allocator;
    const st = try parseStatus(a, fixture);
    defer a.free(st.files);

    try testing.expectEqualStrings("(detached)", st.branch);
    try testing.expectEqual(@as(u64, 0), st.ahead);
    try testing.expectEqual(@as(u64, 7), st.behind);
    try testing.expectEqual(@as(usize, 0), st.files.len);
}

test "parseStatus: a repository with no commits is clean" {
    const fixture =
        \\# branch.oid (initial)
        \\# branch.head master
    ;
    const a = testing.allocator;
    const st = try parseStatus(a, fixture);
    defer a.free(st.files);

    try testing.expectEqualStrings("master", st.branch);
    try testing.expectEqual(@as(u64, 0), st.ahead);
    try testing.expectEqual(@as(u64, 0), st.behind);
    try testing.expectEqual(@as(usize, 0), st.files.len);
}

test "parseStatus: garbage and blank records are ignored" {
    const fixture =
        \\# branch.head main
        \\
        \\1
        \\!
        \\x unknown
        \\? kept.txt
    ;
    const a = testing.allocator;
    const st = try parseStatus(a, fixture);
    defer a.free(st.files);

    try testing.expectEqual(@as(usize, 1), st.files.len);
    try testing.expectEqualStrings("kept.txt", st.files[0].path);
    try testing.expectEqualStrings("??", st.files[0].status);
}

test "parseBranches: upstream, ahead, behind, gone and no upstream" {
    const fixture = "main\torigin/main\t[ahead 2, behind 1]\n" ++
        "feature\t\t\n" ++
        "old\torigin/old\t[gone]\n" ++
        "behind\torigin/main\t[behind 4]\n";
    const a = testing.allocator;
    const branches = try parseBranches(a, fixture);
    defer a.free(branches);

    try testing.expectEqual(@as(usize, 4), branches.len);

    try testing.expectEqualStrings("main", branches[0].name);
    try testing.expectEqualStrings("origin/main", branches[0].upstream);
    try testing.expectEqual(@as(u64, 2), branches[0].ahead);
    try testing.expectEqual(@as(u64, 1), branches[0].behind);

    try testing.expectEqualStrings("feature", branches[1].name);
    try testing.expectEqualStrings("", branches[1].upstream);
    try testing.expectEqual(@as(u64, 0), branches[1].ahead);
    try testing.expectEqual(@as(u64, 0), branches[1].behind);

    try testing.expectEqualStrings("old", branches[2].name);
    try testing.expectEqual(@as(u64, 0), branches[2].ahead);

    try testing.expectEqualStrings("behind", branches[3].name);
    try testing.expectEqual(@as(u64, 4), branches[3].behind);
}

test "diff clamps context to the documented range" {
    try testing.expectEqual(@as(u8, 0), clampContext(0));
    try testing.expectEqual(@as(u8, 10), clampContext(10));
    try testing.expectEqual(@as(u8, 10), clampContext(200));
}

test "init, status, diff and branches in a real repository" {
    const a = testing.allocator;
    var threaded: Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = threaded.io();

    if (!try gitAvailable(a, io)) return error.SkipZigTest;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    defer a.free(root);

    try init(a, io, root);
    try testing.expectError(error.AlreadyRepo, init(a, io, root));

    // An unborn HEAD must still name the branch a client is on.
    {
        const branches = try branchesJson(a, io, root);
        defer a.free(branches);
        var parsed = try std.json.parseFromSlice(std.json.Value, a, branches, .{});
        defer parsed.deinit();
        const current = jsonString(parsed.value, "current") orelse return error.TestExpectedStatus;
        try testing.expect(current.len > 0);
        try testing.expectEqual(@as(usize, 0), jsonArray(parsed.value, "branches").len);
    }
    {
        const status = try statusJson(a, io, root);
        defer a.free(status);
        var parsed = try std.json.parseFromSlice(std.json.Value, a, status, .{});
        defer parsed.deinit();
        try expectJsonBool(parsed.value, "clean", true);
        try testing.expectEqual(@as(usize, 0), jsonArray(parsed.value, "files").len);
    }

    try testGit(a, io, root, &.{ "git", "config", "user.email", "vcs-test@example.com" });
    try testGit(a, io, root, &.{ "git", "config", "user.name", "VCS Test" });
    try testGit(a, io, root, &.{ "git", "config", "commit.gpgsign", "false" });

    try tmp.dir.writeFile(io, .{ .sub_path = "a.txt", .data = "one\n" });
    try testGit(a, io, root, &.{ "git", "add", "a.txt" });
    try testGit(a, io, root, &.{ "git", "commit", "-m", "initial" });
    try testGit(a, io, root, &.{ "git", "branch", "-M", "main" });

    {
        const status = try statusJson(a, io, root);
        defer a.free(status);
        var parsed = try std.json.parseFromSlice(std.json.Value, a, status, .{});
        defer parsed.deinit();
        try expectJsonString(parsed.value, "branch", "main");
        try expectJsonBool(parsed.value, "clean", true);
        try expectJsonInt(parsed.value, "ahead", 0);
        try expectJsonInt(parsed.value, "behind", 0);
        try testing.expectEqual(@as(usize, 0), jsonArray(parsed.value, "files").len);
    }

    {
        const patch = try diff(a, io, root, .working, "", 3);
        defer a.free(patch);
        try testing.expectEqual(@as(usize, 0), patch.len);
    }

    try tmp.dir.writeFile(io, .{ .sub_path = "a.txt", .data = "two\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "new.txt", .data = "new\n" });

    {
        const status = try statusJson(a, io, root);
        defer a.free(status);
        var parsed = try std.json.parseFromSlice(std.json.Value, a, status, .{});
        defer parsed.deinit();
        try expectJsonBool(parsed.value, "clean", false);
        const files = jsonArray(parsed.value, "files");
        try testing.expectEqual(@as(usize, 2), files.len);
        try testing.expectEqualStrings(".M", statusOf(files, "a.txt") orelse return error.TestExpectedStatus);
        try testing.expectEqualStrings("??", statusOf(files, "new.txt") orelse return error.TestExpectedStatus);
    }

    {
        const patch = try diff(a, io, root, .working, "", 3);
        defer a.free(patch);
        try testing.expect(std.mem.find(u8, patch, "-one") != null);
        try testing.expect(std.mem.find(u8, patch, "+two") != null);
    }

    try testGit(a, io, root, &.{ "git", "add", "a.txt" });

    {
        const patch = try diff(a, io, root, .working, "", 3);
        defer a.free(patch);
        try testing.expectEqual(@as(usize, 0), patch.len);
    }

    {
        const patch = try diff(a, io, root, .staged, "", 3);
        defer a.free(patch);
        try testing.expect(std.mem.find(u8, patch, "+two") != null);
    }

    try testing.expectError(error.NoBase, diff(a, io, root, .branch, "", 3));

    try testGit(a, io, root, &.{ "git", "commit", "-m", "second" });
    {
        const patch = try diff(a, io, root, .branch, "HEAD~1", 3);
        defer a.free(patch);
        try testing.expect(std.mem.find(u8, patch, "+two") != null);
    }

    {
        const branches = try branchesJson(a, io, root);
        defer a.free(branches);
        var parsed = try std.json.parseFromSlice(std.json.Value, a, branches, .{});
        defer parsed.deinit();
        try expectJsonString(parsed.value, "current", "main");
        const list = jsonArray(parsed.value, "branches");
        try testing.expectEqual(@as(usize, 1), list.len);
        try testing.expectEqualStrings("main", jsonString(list[0], "name") orelse return error.TestExpectedStatus);
        try testing.expectEqualStrings("", jsonString(list[0], "upstream") orelse return error.TestExpectedStatus);
    }

    // Empty base resolves through @{upstream}. A local branch is a valid
    // upstream, so the test needs no remote.
    try testGit(a, io, root, &.{ "git", "branch", "base", "HEAD~1" });
    try testGit(a, io, root, &.{ "git", "branch", "--set-upstream-to=base", "main" });
    {
        const patch = try diff(a, io, root, .branch, "", 3);
        defer a.free(patch);
        try testing.expect(std.mem.find(u8, patch, "+two") != null);
    }

    // std.testing.tmpDir lives under .zig-cache, which is inside this
    // repository, so a "no repository" probe needs a path outside every work
    // tree. The system temp directory is the portable choice.
    const temp = (try systemTempDir(a)) orelse return error.SkipZigTest;
    defer a.free(temp);
    if (!std.fs.path.isAbsolute(temp)) return error.SkipZigTest;
    var random: [8]u8 = undefined;
    io.random(&random);
    const plain = try std.fmt.allocPrint(a, "{s}{c}oi-vcs-nonrepo-{x}", .{
        std.mem.trimEnd(u8, temp, "\\/"),
        std.fs.path.sep,
        std.mem.readInt(u64, &random, .little),
    });
    defer a.free(plain);
    try Io.Dir.createDirAbsolute(io, plain, .default_dir);
    defer Io.Dir.cwd().deleteTree(io, plain) catch {};

    const probe = statusJson(a, io, plain);
    if (probe) |body| {
        a.free(body);
        return error.TestUnexpectedResult;
    } else |err| try testing.expectEqual(error.NoRepo, err);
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
    const out = try finish(a, try runGit(a, io, cwd, argv, max_git), false);
    a.free(out);
}

fn expectJsonString(v: std.json.Value, key: []const u8, want: []const u8) !void {
    try testing.expectEqualStrings(want, jsonString(v, key) orelse return error.TestExpectedStatus);
}

fn expectJsonBool(v: std.json.Value, key: []const u8, want: bool) !void {
    const got = switch (v) {
        .object => |o| o.get(key) orelse return error.TestExpectedStatus,
        else => return error.TestExpectedStatus,
    };
    try testing.expectEqual(want, switch (got) {
        .bool => |b| b,
        else => return error.TestExpectedStatus,
    });
}

fn expectJsonInt(v: std.json.Value, key: []const u8, want: i64) !void {
    const got = switch (v) {
        .object => |o| o.get(key) orelse return error.TestExpectedStatus,
        else => return error.TestExpectedStatus,
    };
    try testing.expectEqual(want, switch (got) {
        .integer => |n| n,
        else => return error.TestExpectedStatus,
    });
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

fn statusOf(files: []const std.json.Value, path: []const u8) ?[]const u8 {
    for (files) |f| {
        const p = jsonString(f, "path") orelse continue;
        if (std.mem.eql(u8, p, path)) return jsonString(f, "status");
    }
    return null;
}


/// The checked-out branch for `cwd`, or null when it is not a repository.
/// Reads `.git/HEAD` instead of running git, so a header can call it cheaply;
/// a linked worktree's `gitdir` file is followed. A detached head reports its
/// short commit id.
pub fn branchName(a: Allocator, io: Io, cwd: []const u8) ?[]const u8 {
    const dot = std.fs.path.join(a, &.{ cwd, ".git" }) catch return null;
    defer a.free(dot);
    const head = std.fs.path.join(a, &.{ dot, "HEAD" }) catch return null;
    if (util.readFile(a, io, head, 4096)) |body| {
        defer a.free(body);
        return parseHead(a, body);
    }
    const link = util.readFile(a, io, dot, 4096) orelse return null;
    defer a.free(link);
    const line = std.mem.trim(u8, link, " \t\r\n");
    if (!std.mem.startsWith(u8, line, "gitdir:")) return null;
    const target = std.mem.trim(u8, line[7..], " \t");
    const git_dir = std.fs.path.resolve(a, &.{ cwd, target }) catch return null;
    defer a.free(git_dir);
    const real = std.fs.path.join(a, &.{ git_dir, "HEAD" }) catch return null;
    const body = util.readFile(a, io, real, 4096) orelse return null;
    defer a.free(body);
    return parseHead(a, body);
}

fn parseHead(a: Allocator, body: []const u8) ?[]const u8 {
    const line = std.mem.trim(u8, body, " \t\r\n");
    if (std.mem.startsWith(u8, line, "ref: ")) {
        const ref = line[5..];
        if (std.mem.lastIndexOfScalar(u8, ref, '/')) |i| return a.dupe(u8, ref[i + 1 ..]) catch null;
        return a.dupe(u8, ref) catch null;
    }
    return a.dupe(u8, line[0..@min(line.len, 7)]) catch null;
}
