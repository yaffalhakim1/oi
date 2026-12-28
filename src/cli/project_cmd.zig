//! `/project`: list the known projects, add one, or hide one from the list.
//! It reads and writes the same store rows as `GET/POST/DELETE /project`.

const std = @import("std");
const oi = @import("oi");
const commands = @import("commands.zig");
const worktree_cmd = @import("worktree_cmd.zig");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const util = oi.util;

pub const usage =
    \\usage:
    \\  /project                       list known projects
    \\  /project add <dir>             add an existing directory
    \\  /project remove <dir>          hide a project (its sessions stay)
    \\
;

pub fn run(k: *oi.Kernel, a: Allocator, w: *Io.Writer, rest: []const u8) !void {
    const eql = std.mem.eql;
    const trimmed = util.trimSpace(rest);
    const end = std.mem.findAny(u8, trimmed, " \t\r\n") orelse trimmed.len;
    const verb = trimmed[0..end];
    const arg = std.mem.trim(u8, trimmed[end..], " \t\r\n");
    if (verb.len == 0 or eql(u8, verb, "list") or eql(u8, verb, "ls")) return list(k, a, w);
    if (eql(u8, verb, "help") or eql(u8, verb, "--help") or eql(u8, verb, "-h")) return w.writeAll(usage);
    if (!eql(u8, verb, "add") and !eql(u8, verb, "remove") and !eql(u8, verb, "rm")) {
        try w.print("unknown /project subcommand {s}\n", .{verb});
        return w.writeAll(usage);
    }
    if (arg.len == 0) return w.writeAll(usage);
    const dir = absDir(a, k.env, arg) catch {
        try w.writeAll("the directory must be absolute (or start with ~)\n");
        return;
    };
    const shown = try worktree_cmd.tildePath(a, k.env, dir);
    if (eql(u8, verb, "add")) {
        var d = Io.Dir.cwd().openDir(k.io, dir, .{}) catch {
            try w.print("not a directory: {s}\n", .{shown});
            return;
        };
        d.close(k.io);
        k.store.addProject(dir) catch |e| {
            try w.print("cannot add the project: {s}\n", .{@errorName(e)});
            return;
        };
        try w.print("added project {s}\n", .{shown});
        return;
    }
    k.store.removeProject(dir) catch |e| {
        try w.print("cannot remove the project: {s}\n", .{@errorName(e)});
        return;
    };
    try w.print("removed project {s}\n", .{shown});
}

fn list(k: *oi.Kernel, a: Allocator, w: *Io.Writer) !void {
    const projects = k.store.listProjects(a) catch &.{};
    if (projects.len == 0) return w.writeAll("no projects yet\n");
    for (projects) |p| {
        var day: [10]u8 = undefined;
        try w.print("{s} {s}  {d} session{s}  {s}\n", .{
            if (std.mem.eql(u8, p.path, k.cfg.cwd)) "●" else " ",
            try worktree_cmd.tildePath(a, k.env, p.path),
            p.sessions,
            if (p.sessions == 1) "" else "s",
            commands.formatDate(&day, p.last_ns),
        });
    }
}

fn absDir(a: Allocator, env: *const std.process.Environ.Map, raw: []const u8) error{ NotAbsolute, OutOfMemory }![]const u8 {
    const t = util.trimSpace(raw);
    const home = util.homeDir(env);
    const full = if (std.mem.eql(u8, t, "~"))
        home
    else if (std.mem.startsWith(u8, t, "~/") or std.mem.startsWith(u8, t, "~\\"))
        try util.join(a, &.{ home, t[2..] })
    else
        t;
    if (full.len == 0 or !std.fs.path.isAbsolute(full)) return error.NotAbsolute;
    return std.fs.path.resolveAlloc(a, &.{full});
}