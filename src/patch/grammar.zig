//! The patch text grammar: `*** Begin Patch` ... `*** End Patch`, with
//! add, delete and update operations. Parsing and hunk matching live here
//! and import nothing that touches the kernel or the filesystem, so the
//! capability gate can enumerate a patch's paths before any write.

const std = @import("std");
const Allocator = std.mem.Allocator;
const util = @import("../util.zig");

pub const LineKind = enum { context, remove, add };

pub const HunkLine = struct {
    kind: LineKind,
    text: []const u8,
};

pub const Hunk = struct {
    /// The `@@ <context>` label. It names the hunk in error messages and is
    /// never matched against the file.
    context: []const u8,
    lines: []const HunkLine,
};

pub const Add = struct {
    path: []const u8,
    content: []const u8,
};

pub const Delete = struct {
    path: []const u8,
};

pub const Update = struct {
    path: []const u8,
    /// "" when the update stays in place.
    move_to: []const u8 = "",
    hunks: []const Hunk,
};

pub const Op = union(enum) {
    add: Add,
    delete: Delete,
    update: Update,
};

pub const Patch = struct {
    ops: []const Op,
};

/// A parsed patch, or the first problem found (one line, no newline).
pub const Result = union(enum) {
    patch: Patch,
    problem: []const u8,
};

pub fn pathOf(op: Op) []const u8 {
    return switch (op) {
        .add => |x| x.path,
        .delete => |x| x.path,
        .update => |x| x.path,
    };
}

pub fn moveOf(op: Op) []const u8 {
    return switch (op) {
        .update => |x| x.move_to,
        else => "",
    };
}

const Parser = struct {
    a: Allocator,
    lines: []const []const u8,
    i: usize = 0,
    problem: []const u8 = "",

    fn setProblem(p: *Parser, comptime fmt: []const u8, args: anytype) Allocator.Error!?Op {
        p.problem = try std.fmt.allocPrint(p.a, fmt, args);
        return null;
    }

    fn blank(p: *const Parser, i: usize) bool {
        return util.trimSpace(p.lines[i]).len == 0;
    }

    fn skipBlank(p: *Parser) void {
        while (p.i < p.lines.len and p.blank(p.i)) p.i += 1;
    }
};

/// `tag` matched on `line`; the trimmed rest, or null when the tag is absent.
fn tagged(line: []const u8, tag: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, line, tag)) return null;
    return util.trimSpace(line[tag.len..]);
}

/// A patch line's text, cut for an error message.
fn snippet(s: []const u8) []const u8 {
    return if (s.len <= 60) s else s[0..60];
}

pub fn parse(a: Allocator, text: []const u8) Allocator.Error!Result {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        // a patch may arrive with CRLF endings; content is compared the same way
        try lines.append(a, std.mem.trimEnd(u8, raw, "\r"));
    }
    var p = Parser{ .a = a, .lines = lines.items };
    p.skipBlank();
    if (p.i >= p.lines.len) return .{ .problem = "the patch is empty" };
    if (!std.mem.eql(u8, util.trimSpace(p.lines[p.i]), "*** Begin Patch")) {
        return .{ .problem = "the patch must start with *** Begin Patch" };
    }
    p.i += 1;
    var ops: std.ArrayList(Op) = .empty;
    while (true) {
        p.skipBlank();
        if (p.i >= p.lines.len) return .{ .problem = "the patch has no *** End Patch" };
        if (std.mem.eql(u8, util.trimSpace(p.lines[p.i]), "*** End Patch")) {
            p.i += 1;
            break;
        }
        const op = try nextOp(&p) orelse return .{ .problem = p.problem };
        try ops.append(a, op);
    }
    p.skipBlank();
    if (p.i < p.lines.len) return .{ .problem = "unexpected text after *** End Patch" };
    return .{ .patch = .{ .ops = ops.items } };
}

fn nextOp(p: *Parser) Allocator.Error!?Op {
    const line = p.lines[p.i];
    if (tagged(line, "*** Add File:")) |path| {
        if (path.len == 0) return p.setProblem("Add File: needs a path", .{});
        return addOp(p, path);
    }
    if (tagged(line, "*** Delete File:")) |path| {
        if (path.len == 0) return p.setProblem("Delete File: needs a path", .{});
        p.i += 1;
        return .{ .delete = .{ .path = path } };
    }
    if (tagged(line, "*** Update File:")) |path| {
        if (path.len == 0) return p.setProblem("Update File: needs a path", .{});
        return updateOp(p, path);
    }
    if (tagged(line, "*** Move to:")) |_| {
        return p.setProblem("Move to: must follow *** Update File:", .{});
    }
    return p.setProblem("unexpected line in the patch: \"{s}\"", .{snippet(line)});
}

fn addOp(p: *Parser, path: []const u8) Allocator.Error!?Op {
    p.i += 1;
    var content: std.ArrayList(u8) = .empty;
    var first = true;
    while (p.i < p.lines.len) {
        const l = p.lines[p.i];
        if (std.mem.startsWith(u8, l, "*** ") or p.blank(p.i)) break;
        if (l.len == 0 or l[0] != '+') {
            return p.setProblem("Add File: {s}: every content line must start with +", .{path});
        }
        if (!first) try content.append(p.a, '\n');
        first = false;
        try content.appendSlice(p.a, l[1..]);
        p.i += 1;
    }
    return .{ .add = .{ .path = path, .content = content.items } };
}

fn updateOp(p: *Parser, path: []const u8) Allocator.Error!?Op {
    if (p.i + 1 >= p.lines.len) return p.setProblem("Update File: {s} has no hunks", .{path});
    p.i += 1;
    var move_to: []const u8 = "";
    if (tagged(p.lines[p.i], "*** Move to:")) |target| {
        if (target.len == 0) return p.setProblem("Move to: needs a path", .{});
        move_to = target;
        p.i += 1;
    }
    var hunks: std.ArrayList(Hunk) = .empty;
    while (p.i < p.lines.len) {
        const l = p.lines[p.i];
        if (std.mem.startsWith(u8, l, "*** ") or p.blank(p.i)) break;
        if (!std.mem.startsWith(u8, l, "@@")) {
            return p.setProblem("Update File: {s}: expected @@ before a hunk line, got \"{s}\"", .{ path, snippet(l) });
        }
        const h = try hunk(p, l) orelse return null;
        try hunks.append(p.a, h);
    }
    if (hunks.items.len == 0 and move_to.len == 0) {
        return p.setProblem("Update File: {s} has no hunks", .{path});
    }
    return .{ .update = .{ .path = path, .move_to = move_to, .hunks = hunks.items } };
}

fn hunk(p: *Parser, header: []const u8) Allocator.Error!?Hunk {
    const context = util.trimSpace(header[2..]);
    p.i += 1;
    var lines: std.ArrayList(HunkLine) = .empty;
    while (p.i < p.lines.len) {
        const l = p.lines[p.i];
        if (l.len == 0 or util.trimSpace(l).len == 0) break;
        if (std.mem.startsWith(u8, l, "@@") or std.mem.startsWith(u8, l, "*** ")) break;
        const kind: LineKind = switch (l[0]) {
            ' ' => .context,
            '-' => .remove,
            '+' => .add,
            else => {
                p.problem = try std.fmt.allocPrint(p.a, "hunk line must start with a space, - or +: \"{s}\"", .{snippet(l)});
                return null;
            },
        };
        try lines.append(p.a, .{ .kind = kind, .text = l[1..] });
        p.i += 1;
    }
    if (lines.items.len == 0) {
        p.problem = try std.fmt.allocPrint(p.a, "hunk \"{s}\" is empty", .{snippet(context)});
        return null;
    }
    return .{ .context = context, .lines = lines.items };
}

// ---- applying hunks ---------------------------------------------------------------

pub const Applied = union(enum) {
    text: []const u8,
    problem: []const u8,
};

const Step = union(enum) {
    ok: void,
    problem: []const u8,
};

/// Applies `hunks` to `text`, in order, on a line array split on '\n' so the
/// file's exact line-ending shape round-trips. Every hunk must match exactly
/// once; the first problem is returned.
pub fn apply(a: Allocator, text: []const u8, hunks: []const Hunk) Allocator.Error!Applied {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| try lines.append(a, l);
    for (hunks, 0..) |h, index| {
        switch (try applyHunk(a, &lines, h, index)) {
            .ok => {},
            .problem => |problem| return .{ .problem = problem },
        }
    }
    return .{ .text = try std.mem.join(a, "\n", lines.items) };
}

fn oldCount(h: Hunk) usize {
    var n: usize = 0;
    for (h.lines) |l| if (l.kind != .add) {
        n += 1;
    };
    return n;
}

fn fitsLine(file_line: []const u8, patch_line: []const u8) bool {
    const f = if (file_line.len > 0 and file_line[file_line.len - 1] == '\r') file_line[0 .. file_line.len - 1] else file_line;
    return std.mem.eql(u8, f, patch_line);
}

fn fitsAt(lines: []const []const u8, at: usize, h: Hunk) bool {
    var j = at;
    for (h.lines) |l| {
        if (l.kind == .add) continue;
        if (j >= lines.len or !fitsLine(lines[j], l.text)) return false;
        j += 1;
    }
    return true;
}

const Found = struct { count: usize, at: usize };

fn findUnique(lines: []const []const u8, h: Hunk) Found {
    var found: Found = .{ .count = 0, .at = 0 };
    const n = oldCount(h);
    // no context and no removed lines: there is nothing to locate the hunk by
    if (n == 0) return found;
    if (lines.len < n) return found;
    var i: usize = 0;
    while (i + n <= lines.len) : (i += 1) {
        if (!fitsAt(lines, i, h)) continue;
        found.count += 1;
        found.at = i;
        if (found.count > 1) return found;
    }
    return found;
}

/// A hunk named for an error message: its @@ label, or its position.
fn describe(a: Allocator, h: Hunk, index: usize) Allocator.Error![]const u8 {
    return if (h.context.len > 0)
        std.fmt.allocPrint(a, "hunk {d} (@@ {s})", .{ index + 1, snippet(h.context) })
    else
        std.fmt.allocPrint(a, "hunk {d}", .{index + 1});
}

fn applyHunk(a: Allocator, lines: *std.ArrayList([]const u8), h: Hunk, index: usize) Allocator.Error!Step {
    const found = findUnique(lines.items, h);
    if (found.count == 0) {
        return .{ .problem = try std.fmt.allocPrint(a, "{s} does not match any lines in the file", .{try describe(a, h, index)}) };
    }
    if (found.count > 1) {
        return .{ .problem = try std.fmt.allocPrint(a, "{s} matches more than one place in the file; add surrounding context to disambiguate", .{try describe(a, h, index)}) };
    }
    const crlf = lines.items.len > found.at and std.mem.endsWith(u8, lines.items[found.at], "\r");
    try splice(a, lines, found.at, h, crlf);
    return .ok;
}

fn splice(a: Allocator, lines: *std.ArrayList([]const u8), at: usize, h: Hunk, crlf: bool) Allocator.Error!void {
    var out: std.ArrayList([]const u8) = .empty;
    try out.appendSlice(a, lines.items[0..at]);
    var j = at;
    for (h.lines) |l| switch (l.kind) {
        .context => {
            try out.append(a, lines.items[j]);
            j += 1;
        },
        .remove => j += 1,
        .add => try out.append(a, if (crlf) try std.mem.concat(a, u8, &.{ l.text, "\r" }) else l.text),
    };
    try out.appendSlice(a, lines.items[j..]);
    lines.* = out;
}

test "parse and apply an add, an update and a delete" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\*** Begin Patch
        \\*** Add File: a.txt
        \\+one
        \\+two
        \\*** Update File: b.txt
        \\@@ keep
        \\ keep
        \\-old
        \\+new
        \\*** Delete File: c.txt
        \\*** End Patch
    ;
    const parsed = try parse(a, text);
    const patch = switch (parsed) {
        .problem => |p| {
            std.debug.print("problem: {s}\n", .{p});
            return error.UnexpectedProblem;
        },
        .patch => |p| p,
    };
    try std.testing.expectEqual(@as(usize, 3), patch.ops.len);
    try std.testing.expectEqualStrings("a.txt", pathOf(patch.ops[0]));
    try std.testing.expectEqualStrings("one\ntwo", patch.ops[0].add.content);
    const up = patch.ops[1].update;
    try std.testing.expectEqualStrings("keep", up.hunks[0].context);
    const applied = try apply(a, "keep\nold\n", up.hunks);
    try std.testing.expectEqualStrings("keep\nnew\n", switch (applied) {
        .text => |t| t,
        .problem => |p| {
            std.debug.print("problem: {s}\n", .{p});
            return error.UnexpectedProblem;
        },
    });
}

test "a hunk that matches twice is rejected" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const h: Hunk = .{ .context = "dup", .lines = &.{.{ .kind = .remove, .text = "same" }} };
    const res = try apply(a, "same\nsame\n", &.{h});
    const problem = switch (res) {
        .problem => |p| p,
        .text => return error.ExpectedProblem,
    };
    try std.testing.expect(std.mem.find(u8, problem, "more than one place") != null);
}

test "a hunk with no context or removed lines is rejected" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const h: Hunk = .{ .context = "add only", .lines = &.{.{ .kind = .add, .text = "new" }} };
    const res = try apply(a, "one\n", &.{h});
    try std.testing.expect(res == .problem);
}
