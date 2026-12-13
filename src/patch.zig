//! The `patch` tool: several file edits from one patch text. The whole patch
//! is parsed and validated before anything is written, so a bad hunk or a
//! missing file leaves the workspace untouched. The grammar lives in
//! patch/grammar.zig, which the capability gate also reads to decide every
//! path the patch touches; planning lives in patch/plan.zig.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const json = @import("json.zig");
const gate = @import("gate.zig");
const tools = @import("tools.zig");
const grammar = @import("patch/grammar.zig");
const plan = @import("patch/plan.zig");

pub const schema =
    \\{"name":"patch","description":"Apply a multi-file patch in one call (add, delete, update, move). patchText starts with *** Begin Patch and ends with *** End Patch. Each operation is *** Add File: <path> (every content line starts with +), *** Delete File: <path>, or *** Update File: <path> with an optional *** Move to: <path> line and @@ hunks whose lines start with a space (context), - (removed) or + (added). A hunk applies by finding its context and removed lines in order and must match exactly once. The whole patch is validated first: if any part fails, nothing is written.","input_schema":{"type":"object","properties":{"patchText":{"type":"string","description":"the patch, from *** Begin Patch to *** End Patch"}},"required":["patchText"]}}
;

const Change = plan.Change;

pub fn preview(a: Allocator, input: json.Value) []const u8 {
    const parsed = grammar.parse(a, json.str(input, "patchText")) catch return "patch";
    return switch (parsed) {
        .problem => "patch",
        .patch => |p| std.fmt.allocPrint(a, "patch: {d} file{s}", .{ p.ops.len, if (p.ops.len == 1) "" else "s" }) catch "patch",
    };
}

// ---- writing ----------------------------------------------------------------------

fn letter(k: plan.Kind) u8 {
    return switch (k) {
        .add => 'A',
        .modify => 'M',
        .remove => 'D',
    };
}

fn errText(a: Allocator, comptime fmt: []const u8, args: anytype) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(a, fmt, args);
}

/// Writes one change; returns a message when it could not.
fn writeChange(a: Allocator, e: tools.Env, c: Change) Allocator.Error!?[]const u8 {
    const cwd = Io.Dir.cwd();
    if (c.kind != .remove) {
        if (std.fs.path.dirname(c.path)) |dir| cwd.createDirPath(e.io, dir) catch |x| {
            return try errText(a, "cannot create the parent of {s}: {s}", .{ c.path, @errorName(x) });
        };
        cwd.writeFile(e.io, .{ .sub_path = c.path, .data = c.after orelse "" }) catch |x| {
            return try errText(a, "cannot write {s}: {s}", .{ c.path, @errorName(x) });
        };
    } else {
        cwd.deleteFile(e.io, c.path) catch |x| {
            return try errText(a, "cannot delete {s}: {s}", .{ c.path, @errorName(x) });
        };
        return null;
    }
    if (c.move_to.len > 0 and !std.mem.eql(u8, c.move_to, c.path)) {
        if (std.fs.path.dirname(c.move_to)) |dir| cwd.createDirPath(e.io, dir) catch |x| {
            return try errText(a, "cannot create the parent of {s}: {s}", .{ c.move_to, @errorName(x) });
        };
        cwd.rename(c.path, cwd, c.move_to, e.io) catch |x| {
            return try errText(a, "cannot move {s} to {s}: {s}", .{ c.path, c.move_to, @errorName(x) });
        };
    }
    return null;
}

fn reportLine(a: Allocator, e: tools.Env, b: *std.ArrayList(u8), c: Change, indent: []const u8) void {
    const shown = if (c.move_to.len > 0) c.move_to else c.path;
    b.print(a, "\n{s}{c} {s}", .{ indent, letter(c.kind), gate.relToCwd(e.cwd, shown) }) catch {};
    if (c.move_to.len > 0 and !std.mem.eql(u8, c.move_to, c.path)) {
        b.print(a, " (moved from {s})", .{gate.relToCwd(e.cwd, c.path)}) catch {};
    }
}

fn failure(a: Allocator, e: tools.Env, changes: []const Change, at: usize, why: []const u8) Allocator.Error!tools.Output {
    var b: std.ArrayList(u8) = .empty;
    b.print(a, "Patch failed at {s}: {s}", .{ gate.relToCwd(e.cwd, changes[at].path), why }) catch {};
    if (at == 0) {
        b.appendSlice(a, "\nNothing was written.") catch {};
    } else {
        b.appendSlice(a, "\nUpdated before the failure:") catch {};
        for (changes[0..at]) |c| reportLine(a, e, &b, c, "");
    }
    b.appendSlice(a, "\nNot applied:") catch {};
    for (changes[at..]) |c| reportLine(a, e, &b, c, "");
    // files written before the failure still belong in the session's history
    return .{ .content = b.items, .is_error = true, .changes = try snapshots(a, changes[0..at]) };
}

fn snapshots(a: Allocator, changes: []const Change) Allocator.Error![]const tools.FileChange {
    var out: std.ArrayList(tools.FileChange) = .empty;
    for (changes) |c| {
        const moved = c.move_to.len > 0 and !std.mem.eql(u8, c.move_to, c.path) and !plan.samePath(c.move_to, c.path);
        if (!moved) {
            try out.append(a, .{ .path = c.path, .before = c.before, .after = c.after });
            continue;
        }
        try out.append(a, .{ .path = c.path, .before = c.before, .after = null });
        try out.append(a, .{ .path = c.move_to, .before = null, .after = c.after });
    }
    return out.items;
}

pub fn tool(a: Allocator, e: tools.Env, input: json.Value) tools.Output {
    return run(a, e, input) catch .{ .content = "out of memory", .is_error = true };
}

fn run(a: Allocator, e: tools.Env, input: json.Value) Allocator.Error!tools.Output {
    const text = json.str(input, "patchText");
    if (text.len == 0) return .{ .content = "patchText is required", .is_error = true };
    const parsed = try grammar.parse(a, text);
    const patch = switch (parsed) {
        .problem => |problem| return .{ .content = try errText(a, "Patch not applied: {s}", .{problem}), .is_error = true },
        .patch => |p| p,
    };
    const planned = try plan.make(a, e, patch.ops);
    const changes = switch (planned) {
        .problem => |problem| return .{ .content = try errText(a, "Patch not applied: {s}", .{problem}), .is_error = true },
        .changes => |c| c,
    };
    for (changes, 0..) |c, i| {
        if (try writeChange(a, e, c)) |why| return try failure(a, e, changes, i, why);
    }
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(a, "Success. Updated the following files:") catch {};
    for (changes) |c| reportLine(a, e, &out, c, "");
    return .{ .content = out.items, .changes = try snapshots(a, changes) };
}

// ---- tests -------------------------------------------------------------------------

const TestDir = struct {
    threaded: Io.Threaded,
    arena: std.heap.ArenaAllocator,
    tmp: std.testing.TmpDir,
    cwd: []const u8,
    env: std.process.Environ.Map,

    fn init(t: *TestDir) !void {
        t.threaded = .init(std.testing.allocator, .{});
        t.arena = .init(std.testing.allocator);
        t.tmp = std.testing.tmpDir(.{});
        t.env = .init(std.testing.allocator);
        const threaded_io = t.threaded.io();
        t.cwd = try t.tmp.dir.realPathFileAlloc(threaded_io, ".", t.arena.allocator());
        try t.env.put("HOME", t.cwd);
        try t.env.put("XDG_CONFIG_HOME", t.cwd);
    }

    fn deinit(t: *TestDir) void {
        t.env.deinit();
        t.arena.deinit();
        t.tmp.cleanup();
        t.threaded.deinit();
    }

    fn io(t: *TestDir) Io {
        return t.threaded.io();
    }

    fn envv(t: *TestDir) tools.Env {
        return .{ .io = t.io(), .env = &t.env, .cwd = t.cwd };
    }

    fn put(t: *TestDir, rel: []const u8, data: []const u8) !void {
        try t.tmp.dir.writeFile(t.io(), .{ .sub_path = rel, .data = data });
    }

    fn get(t: *TestDir, a: Allocator, rel: []const u8) ![]const u8 {
        return t.tmp.dir.readFileAlloc(t.io(), rel, a, .limited(1 << 20));
    }

    fn exists(t: *TestDir, rel: []const u8) bool {
        _ = t.tmp.dir.statFile(t.io(), rel, .{}) catch return false;
        return true;
    }

    fn run(t: *TestDir, a: Allocator, text: []const u8) tools.Output {
        const input = json.object(a, .{ .patchText = text }) catch return .{ .content = "out of memory", .is_error = true };
        return tool(a, t.envv(), input);
    }
};

fn join(a: Allocator, parts: []const []const u8) []const u8 {
    return std.fs.path.join(a, parts) catch "";
}

test "patch: add, update, delete and move in one call" {
    var t: TestDir = undefined;
    try t.init();
    defer t.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.put("keep.txt", "one\ntwo\nthree\n");
    try t.put("gone.txt", "bye\n");
    try t.put("move.txt", "alpha\n");

    const text =
        \\*** Begin Patch
        \\*** Add File: new/added.txt
        \\+hello
        \\+world
        \\*** Update File: keep.txt
        \\@@ second line
        \\ one
        \\-two
        \\+TWO
        \\*** Delete File: gone.txt
        \\*** Update File: move.txt
        \\*** Move to: moved/renamed.txt
        \\@@ the word
        \\-alpha
        \\+beta
        \\*** End Patch
    ;
    const out = t.run(a, text);
    try std.testing.expect(!out.is_error);
    const expected = try std.fmt.allocPrint(a, "Success. Updated the following files:\nA {s}\nM {s}\nD {s}\nM {s} (moved from {s})", .{
        join(a, &.{ "new", "added.txt" }),
        "keep.txt",
        "gone.txt",
        join(a, &.{ "moved", "renamed.txt" }),
        "move.txt",
    });
    try std.testing.expectEqualStrings(expected, out.content);
    try std.testing.expectEqualStrings("hello\nworld", try t.get(a, "new/added.txt"));
    try std.testing.expectEqualStrings("one\nTWO\nthree\n", try t.get(a, "keep.txt"));
    try std.testing.expect(!t.exists("gone.txt"));
    try std.testing.expect(!t.exists("move.txt"));
    try std.testing.expectEqualStrings("beta\n", try t.get(a, "moved/renamed.txt"));
    // the snapshots cover every file: the delete and the vacated move source
    // have no contents after, the move target had none before
    try std.testing.expectEqual(@as(usize, 5), out.changes.len);
    try std.testing.expect(out.changes[2].after == null);
    try std.testing.expect(out.changes[3].after == null);
    try std.testing.expect(out.changes[4].before == null);
}

test "patch: a hunk that matches twice fails and writes nothing" {
    var t: TestDir = undefined;
    try t.init();
    defer t.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.put("dup.txt", "same\nsame\n");

    const text =
        \\*** Begin Patch
        \\*** Add File: created.txt
        \\+x
        \\*** Update File: dup.txt
        \\@@ repeated line
        \\-same
        \\+changed
        \\*** End Patch
    ;
    const out = t.run(a, text);
    try std.testing.expect(out.is_error);
    try std.testing.expect(std.mem.find(u8, out.content, "more than one place") != null);
    // validation ran first: the add did not happen and the file is untouched
    try std.testing.expect(!t.exists("created.txt"));
    try std.testing.expectEqualStrings("same\nsame\n", try t.get(a, "dup.txt"));
}

test "patch: updating a missing file fails and writes nothing" {
    var t: TestDir = undefined;
    try t.init();
    defer t.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const text =
        \\*** Begin Patch
        \\*** Add File: created.txt
        \\+x
        \\*** Update File: nope.txt
        \\@@ nothing
        \\-a
        \\+b
        \\*** End Patch
    ;
    const out = t.run(a, text);
    try std.testing.expect(out.is_error);
    try std.testing.expect(std.mem.find(u8, out.content, "no such file") != null);
    try std.testing.expect(!t.exists("created.txt"));
    try std.testing.expect(!t.exists("nope.txt"));
}

test "patch: a case-only move renames the file on Windows" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var t: TestDir = undefined;
    try t.init();
    defer t.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.put("case.txt", "old\n");

    const text =
        \\*** Begin Patch
        \\*** Update File: case.txt
        \\*** Move to: CASE.txt
        \\@@ content
        \\-old
        \\+new
        \\*** End Patch
    ;
    const out = t.run(a, text);
    try std.testing.expect(!out.is_error);
    try std.testing.expectEqualStrings("new\n", try t.get(a, "case.txt"));
    var dir = try Io.Dir.cwd().openDir(t.io(), t.cwd, .{ .iterate = true });
    defer dir.close(t.io());
    var it = dir.iterate();
    var found = false;
    while (it.next(t.io()) catch null) |entry| {
        if (std.mem.eql(u8, entry.name, "CASE.txt")) found = true;
    }
    try std.testing.expect(found);
}

test "patch: a deny rule on one path blocks the whole patch" {
    const Kernel = @import("Kernel.zig");
    const Scope = @import("Scope.zig");
    const rules = @import("rules.zig");
    var t: TestDir = undefined;
    try t.init();
    defer t.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.put("mock.jsonl", "{\"text\":\"ok\"}\n");
    try t.put("ok.txt", "ok\n");
    try t.put("secret.txt", "secret\n");
    var diag: Kernel.Diagnostic = .{};
    const k = try Kernel.open(std.testing.allocator, t.io(), &t.env, .{
        .cwd = t.cwd,
        .data_dir = t.cwd,
        .db_path = ":memory:",
        .provider = "mock",
        .mock_script = join(a, &.{ t.cwd, "mock.jsonl" }),
        .mode = .yolo,
        .no_plugins = true,
        .sandbox = .off,
    }, &diag);
    defer k.close();
    const scope = try Scope.create(k, .{ .sid = "s_patch" });
    defer scope.release();
    try k.cfg.permissions.add(a, try rules.parse(.deny, "write(secret.txt)"));

    const text =
        \\*** Begin Patch
        \\*** Update File: ok.txt
        \\@@ content
        \\-ok
        \\+fine
        \\*** Delete File: secret.txt
        \\*** End Patch
    ;
    const input = try json.object(a, .{ .patchText = text });
    const v = try gate.check(k, a, scope, .write, "patch", input);
    try std.testing.expectEqual(gate.Decision.deny, v.decision);
    try std.testing.expect(std.mem.find(u8, v.reason, "denied by permission rule") != null);
    // dispatch stops at the gate, so neither file is touched
    try std.testing.expectEqualStrings("ok\n", try t.get(a, "ok.txt"));
    try std.testing.expectEqualStrings("secret\n", try t.get(a, "secret.txt"));
}
