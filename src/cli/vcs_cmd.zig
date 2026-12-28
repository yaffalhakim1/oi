//! `/git`: show repository state, diffs and branches, or create a repository.
//! It shares `api/vcs.zig` with the HTTP routes, so both clients read git the
//! same way. Output goes to the writer the session hands it.

const std = @import("std");
const oi = @import("oi");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const util = oi.util;
const json = oi.json;
const vcs = oi.api.vcs;

pub const usage =
    \\usage:
    \\  /git [status]                                  working tree summary
    \\  /git diff [working|staged|branch [base]]       unified patch
    \\  /git branches                                  local branches and tracking
    \\  /git init                                      create a repository here
    \\
;

pub fn run(k: *oi.Kernel, a: Allocator, w: *Io.Writer, rest: []const u8) !void {
    const eql = std.mem.eql;
    const trimmed = util.trimSpace(rest);
    const end = std.mem.findAny(u8, trimmed, " \t\r\n") orelse trimmed.len;
    const verb = trimmed[0..end];
    const tail = std.mem.trim(u8, trimmed[end..], " \t\r\n");
    if (verb.len == 0 or eql(u8, verb, "status")) return statusCmd(k, a, w);
    if (eql(u8, verb, "diff")) return diffCmd(k, a, w, tail);
    if (eql(u8, verb, "branches") or eql(u8, verb, "branch")) return branchesCmd(k, a, w);
    if (eql(u8, verb, "init")) return initCmd(k, a, w);
    if (eql(u8, verb, "help") or eql(u8, verb, "--help") or eql(u8, verb, "-h")) return w.writeAll(usage);
    try w.print("unknown /git subcommand {s}\n", .{verb});
    try w.writeAll(usage);
}

fn statusCmd(k: *oi.Kernel, a: Allocator, w: *Io.Writer) !void {
    const raw = vcs.statusJson(a, k.io, k.cfg.cwd) catch |e| return vcsError(w, e);
    const v = json.parseOrNull(a, raw) orelse return w.writeAll("unexpected git status reply\n");
    const branch = json.str(v, "branch");
    const files = json.arr(v, "files");
    const ahead = json.int(v, "ahead");
    const behind = json.int(v, "behind");
    try w.print("branch {s}", .{if (branch.len > 0) branch else "(detached)"});
    if (files.len == 0) {
        try w.writeAll(" · clean");
    } else try w.print(" · {d} changed", .{files.len});
    if (ahead > 0) try w.print(" · ahead {d}", .{ahead});
    if (behind > 0) try w.print(" · behind {d}", .{behind});
    try w.writeByte('\n');
    for (files) |f| {
        if (f != .object) continue;
        try w.print("  {s} {s}\n", .{ json.str(f, "status"), json.str(f, "path") });
    }
}

fn diffCmd(k: *oi.Kernel, a: Allocator, w: *Io.Writer, rest: []const u8) !void {
    const eql = std.mem.eql;
    var mode: vcs.Mode = .working;
    var base: []const u8 = "";
    var context: u8 = 3;
    var words = std.mem.tokenizeAny(u8, rest, " \t\r\n");
    while (words.next()) |word| {
        if (eql(u8, word, "--staged") or eql(u8, word, "--cached") or eql(u8, word, "staged")) {
            mode = .staged;
        } else if (eql(u8, word, "--branch") or eql(u8, word, "branch")) {
            mode = .branch;
        } else if (eql(u8, word, "working")) {
            mode = .working;
        } else if (eql(u8, word, "--context") or eql(u8, word, "-U")) {
            const n = words.next() orelse return w.writeAll(usage);
            context = std.fmt.parseInt(u8, n, 10) catch return w.writeAll(usage);
        } else if (std.mem.startsWith(u8, word, "--context=")) {
            context = std.fmt.parseInt(u8, word["--context=".len..], 10) catch return w.writeAll(usage);
        } else if (std.mem.startsWith(u8, word, "-")) {
            try w.print("unknown option {s}\n", .{word});
            return w.writeAll(usage);
        } else if (mode == .branch and base.len == 0) {
            base = word;
        } else return w.writeAll(usage);
    }
    const patch = vcs.diff(a, k.io, k.cfg.cwd, mode, base, context) catch |e| return vcsError(w, e);
    if (patch.len == 0) return w.writeAll("no changes\n");
    try w.writeAll(patch);
    if (patch[patch.len - 1] != '\n') try w.writeByte('\n');
}

fn branchesCmd(k: *oi.Kernel, a: Allocator, w: *Io.Writer) !void {
    const raw = vcs.branchesJson(a, k.io, k.cfg.cwd) catch |e| return vcsError(w, e);
    const v = json.parseOrNull(a, raw) orelse return w.writeAll("unexpected git branch reply\n");
    const current = json.str(v, "current");
    try w.print("current {s}\n", .{if (current.len > 0) current else "(detached)"});
    for (json.arr(v, "branches")) |b| {
        if (b != .object) continue;
        const name = json.str(b, "name");
        try w.print("{s}{s}", .{ if (std.mem.eql(u8, name, current)) "* " else "  ", name });
        const upstream = json.str(b, "upstream");
        if (upstream.len > 0) try w.print("  → {s}", .{upstream});
        const ahead = json.int(b, "ahead");
        const behind = json.int(b, "behind");
        if (ahead > 0) try w.print("  ahead {d}", .{ahead});
        if (behind > 0) try w.print("  behind {d}", .{behind});
        try w.writeByte('\n');
    }
}

fn initCmd(k: *oi.Kernel, a: Allocator, w: *Io.Writer) !void {
    vcs.init(a, k.io, k.cfg.cwd) catch |e| return vcsError(w, e);
    try w.print("initialized git repository in {s}\n", .{k.cfg.cwd});
}

fn vcsError(w: *Io.Writer, e: vcs.Error) !void {
    const msg = switch (e) {
        error.NoGit => "git is not installed or not on PATH",
        error.NoRepo => "not a git repository (run /git init to create one)",
        error.NoBase => "the branch has no upstream; pass a base revision",
        error.TooLarge => "the output is too large to show",
        error.AlreadyRepo => "this directory is already a git repository",
        error.Failed => "git failed",
        error.OutOfMemory => "out of memory",
    };
    try w.print("{s}\n", .{msg});
}