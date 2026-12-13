//! Planning for the patch tool: every operation is checked against the disk
//! and against the operations before it, and hunks are applied in memory.
//! This module never writes, so a problem found here leaves the tree alone.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const gate = @import("../gate.zig");
const tools = @import("../tools.zig");
const grammar = @import("grammar.zig");

/// Whole files up to this size are read, as edit does.
const max_file: u64 = 256 << 20;

pub const Kind = enum { add, modify, remove };

/// One planned write, already validated. `path` is canonical; `move_to` is
/// the requested (case-preserving) rename target, "" when the file stays put.
pub const Change = struct {
    kind: Kind,
    path: []const u8,
    before: ?[]const u8 = null,
    after: ?[]const u8 = null,
    move_to: []const u8 = "",
};

const State = union(enum) {
    content: []const u8,
    gone: void,
};

const Move = struct {
    /// Canonical target (for state and permission paths).
    abs: []const u8,
    /// The cleaned path the rename actually uses, so a case-only move keeps
    /// the case the patch asked for.
    path: []const u8,
};

const Current = union(enum) {
    content: []const u8,
    missing: void,
    not_file: void,
    failed: void,
};

/// Reads a file that a previous operation in this patch may have changed.
fn diskState(a: Allocator, e: tools.Env, abs: []const u8) Allocator.Error!Current {
    const st = Io.Dir.cwd().statFile(e.io, abs, .{}) catch |x| switch (x) {
        error.FileNotFound => return .missing,
        else => return .failed,
    };
    if (st.kind == .directory) return .not_file;
    const text = Io.Dir.cwd().readFileAlloc(e.io, abs, a, .limited(max_file)) catch |x| switch (x) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .failed,
    };
    return .{ .content = text };
}

pub fn samePath(a: []const u8, b: []const u8) bool {
    return gate.hasPathPrefix(a, b) and gate.hasPathPrefix(b, a);
}

const Planning = struct {
    a: Allocator,
    e: tools.Env,
    state: std.StringHashMapUnmanaged(State) = .empty,
    changes: std.ArrayList(Change) = .empty,
    problem: []const u8 = "",

    fn fail(pl: *Planning, comptime fmt: []const u8, args: anytype) Allocator.Error!bool {
        pl.problem = try std.fmt.allocPrint(pl.a, fmt, args);
        return false;
    }

    fn current(pl: *Planning, abs: []const u8) Allocator.Error!Current {
        if (pl.state.get(abs)) |s| return switch (s) {
            .content => |c| .{ .content = c },
            .gone => .missing,
        };
        return diskState(pl.a, pl.e, abs);
    }

    fn canonical(pl: *Planning, path: []const u8) Allocator.Error![]const u8 {
        return gate.canonicalPath(pl.a, pl.e.io, pl.e.env, pl.e.cwd, path);
    }

    fn add(pl: *Planning, x: grammar.Add) Allocator.Error!bool {
        const abs = try pl.canonical(x.path);
        switch (try pl.current(abs)) {
            .missing => {},
            .content, .not_file => return pl.fail("cannot add {s}: the file already exists", .{x.path}),
            .failed => return pl.fail("cannot add {s}: the path cannot be read", .{x.path}),
        }
        try pl.state.put(pl.a, abs, .{ .content = x.content });
        try pl.changes.append(pl.a, .{ .kind = .add, .path = abs, .after = x.content });
        return true;
    }

    fn remove(pl: *Planning, x: grammar.Delete) Allocator.Error!bool {
        const abs = try pl.canonical(x.path);
        const before = switch (try pl.current(abs)) {
            .content => |c| c,
            .missing => return pl.fail("cannot delete {s}: no such file", .{x.path}),
            .not_file => return pl.fail("cannot delete {s}: it is a directory", .{x.path}),
            .failed => return pl.fail("cannot read {s}", .{x.path}),
        };
        try pl.state.put(pl.a, abs, .{ .gone = {} });
        try pl.changes.append(pl.a, .{ .kind = .remove, .path = abs, .before = before });
        return true;
    }

    fn update(pl: *Planning, x: grammar.Update) Allocator.Error!bool {
        const abs = try pl.canonical(x.path);
        const before = switch (try pl.current(abs)) {
            .content => |c| c,
            .missing => return pl.fail("cannot update {s}: no such file", .{x.path}),
            .not_file => return pl.fail("cannot update {s}: it is a directory", .{x.path}),
            .failed => return pl.fail("cannot read {s}", .{x.path}),
        };
        const applied = try grammar.apply(pl.a, before, x.hunks);
        const after = switch (applied) {
            .problem => |problem| return pl.fail("cannot update {s}: {s}", .{ x.path, problem }),
            .text => |text| text,
        };
        var move: ?Move = null;
        if (x.move_to.len > 0) move = try pl.moveTarget(abs, x) orelse return false;
        if (move) |m| if (!samePath(m.abs, abs)) try pl.state.put(pl.a, abs, .{ .gone = {} });
        try pl.state.put(pl.a, if (move) |m| m.abs else abs, .{ .content = after });
        try pl.changes.append(pl.a, .{
            .kind = .modify,
            .path = abs,
            .before = before,
            .after = after,
            .move_to = if (move) |m| m.path else "",
        });
        return true;
    }

    /// Validates `*** Move to:`: the target must be new, except when it is
    /// the source itself (a case-only rename, which Windows resolves to the
    /// same file).
    fn moveTarget(pl: *Planning, src: []const u8, x: grammar.Update) Allocator.Error!?Move {
        const path = try std.fs.path.resolve(pl.a, &.{ pl.e.cwd, x.move_to });
        const abs = try pl.canonical(x.move_to);
        if (samePath(abs, src)) return .{ .abs = abs, .path = path };
        switch (try pl.current(abs)) {
            .missing => {},
            .content, .not_file => {
                pl.problem = try std.fmt.allocPrint(pl.a, "cannot move {s} to {s}: the target already exists", .{ x.path, x.move_to });
                return null;
            },
            .failed => {
                pl.problem = try std.fmt.allocPrint(pl.a, "cannot move {s} to {s}: the target cannot be read", .{ x.path, x.move_to });
                return null;
            },
        }
        return .{ .abs = abs, .path = path };
    }
};

pub const Plan = union(enum) {
    changes: []const Change,
    problem: []const u8,
};

pub fn make(a: Allocator, e: tools.Env, ops: []const grammar.Op) Allocator.Error!Plan {
    var pl = Planning{ .a = a, .e = e };
    for (ops) |op| {
        const ok = switch (op) {
            .add => |x| try pl.add(x),
            .delete => |x| try pl.remove(x),
            .update => |x| try pl.update(x),
        };
        if (!ok) return .{ .problem = pl.problem };
    }
    return .{ .changes = pl.changes.items };
}
