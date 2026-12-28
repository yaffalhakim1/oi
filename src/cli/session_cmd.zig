//! Session housekeeping and checkpoint transfer for the slash commands:
//! rename, archive, unarchive, delete, family and checkpoint. The functions
//! write to the session's writer so line mode and the full-screen UI share
//! one surface.

const std = @import("std");
const oi = @import("oi");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const util = oi.util;
const checkpoint = oi.checkpoint;

pub fn renameCmd(k: *oi.Kernel, a: Allocator, w: *Io.Writer, sid: []const u8, title: []const u8) !void {
    if (sid.len == 0) return w.writeAll("no session yet\n");
    const text = util.trimSpace(title);
    if (text.len == 0) return w.writeAll("usage: /rename <title>\n");
    if (!k.store.renameSession(sid, text)) return w.print("no session {s}\n", .{sid});
    oi.title.announce(k, sid, text);
    try w.print("renamed {s} · {s}\n", .{ checkpoint.shortId(sid), text });
    _ = a;
}

/// Returns true when the current session was archived, so the caller can
/// start a fresh session instead of keeping an archived one open.
pub fn archiveCmd(k: *oi.Kernel, a: Allocator, w: *Io.Writer, which: []const u8, current: []const u8, archived: bool) !bool {
    const id = if (which.len > 0) which else current;
    if (id.len == 0) {
        try w.writeAll("no session yet\n");
        return false;
    }
    const info = (k.store.getSession(a, id) catch null) orelse {
        try w.print("no session {s}\n", .{id});
        return false;
    };
    if (!k.store.setArchived(info.id, archived)) {
        try w.print("no session {s}\n", .{info.id});
        return false;
    }
    try w.print("{s} {s} · {s}\n", .{
        if (archived) "archived" else "unarchived",
        info.id,
        util.firstLine(info.title, 60),
    });
    return archived and std.mem.eql(u8, info.id, current);
}

/// Requires explicit confirmation (`--yes`) before it removes anything.
/// Returns true when the current session was deleted.
pub fn deleteCmd(k: *oi.Kernel, a: Allocator, w: *Io.Writer, which: []const u8, current: []const u8, confirmed: bool) !bool {
    const id = if (which.len > 0) which else current;
    if (id.len == 0) {
        try w.writeAll("no session yet\n");
        return false;
    }
    const info = (k.store.getSession(a, id) catch null) orelse {
        try w.print("no session {s}\n", .{id});
        return false;
    };
    if (!confirmed) {
        try w.print("this deletes {s} and its sub-agent sessions. run /delete {s} --yes to confirm.\n", .{ info.id, info.id });
        return false;
    }
    if (k.scopeOf(info.id) != null) {
        try w.writeAll("the session is busy; wait for the turn to end\n");
        return false;
    }
    const n = k.store.deleteSession(a, info.id) catch |e| {
        try w.print("delete failed: {s}\n", .{@errorName(e)});
        return false;
    };
    oi.artifact_blobs.sweepOrphanBlobs(a, k.io, k.store.db, k.cfg.data_dir);
    try w.print("deleted {s} ({d} session{s})\n", .{ info.id, n, if (n == 1) "" else "s" });
    return std.mem.eql(u8, info.id, current);
}

pub fn familyCmd(k: *oi.Kernel, a: Allocator, w: *Io.Writer, sid: []const u8) !void {
    if (sid.len == 0) return w.writeAll("no session yet\n");
    const info = (k.store.getSession(a, sid) catch null) orelse return w.writeAll("no such session\n");
    try w.print("{s}  {s: <10} {s: <8} {s}\n", .{
        info.id,
        if (info.agent.len > 0) info.agent else "root",
        "session",
        util.firstLine(info.title, 60),
    });
    const kids = k.store.descendants(a, sid) catch &.{};
    if (kids.len == 0) return w.writeAll("no sub-agent sessions\n");
    var depths: std.StringHashMapUnmanaged(usize) = .empty;
    try depths.put(a, sid, 0);
    for (kids) |c| {
        const depth = (depths.get(c.parent_session) orelse 0) + 1;
        try depths.put(a, c.id, depth);
        var state: []const u8 = "done";
        for (k.agents.children.items) |live| if (std.mem.eql(u8, live.id, c.id)) {
            state = @tagName(live.state);
        };
        const pad = depth * 2;
        try w.print("{s}{s}  {s: <10} {s: <8} {s}\n", .{
            "                    "[0..@min(pad, 20)],
            c.id,
            c.agent,
            state,
            util.firstLine(c.title, 60),
        });
    }
}

/// `/checkpoint export [file]` and `/checkpoint import <file>`. Import returns
/// the new session id so the caller can switch to it.
pub fn checkpointCmd(k: *oi.Kernel, a: Allocator, w: *Io.Writer, sid: []const u8, rest: []const u8) !?[]const u8 {
    const eql = std.mem.eql;
    const trimmed = util.trimSpace(rest);
    const end = std.mem.findAny(u8, trimmed, " \t\r\n") orelse trimmed.len;
    const verb = trimmed[0..end];
    const arg = std.mem.trim(u8, trimmed[end..], " \t\r\n");
    if (eql(u8, verb, "export")) {
        if (sid.len == 0) {
            try w.writeAll("no session yet\n");
            return null;
        }
        const data = checkpoint.exportSession(k, a, sid) catch |e| {
            try w.print("export failed: {s}\n", .{@errorName(e)});
            return null;
        };
        if (arg.len > 0) {
            util.writeFile(k.io, arg, data) catch |e| {
                try w.print("write failed: {s}\n", .{@errorName(e)});
                return null;
            };
            try w.print("exported {s} → {s} ({d} bytes)\n", .{ sid, arg, data.len });
        } else try w.writeAll(data);
        return null;
    }
    if (eql(u8, verb, "import")) {
        if (arg.len == 0) {
            try w.writeAll("usage: /checkpoint export [file] | /checkpoint import <file>\n");
            return null;
        }
        const data = util.readFile(a, k.io, arg, 1 << 30) orelse {
            try w.print("read failed: {s}\n", .{arg});
            return null;
        };
        const new_sid = checkpoint.importSession(k, a, data, k.cfg.cwd) catch |e| {
            try w.print("{s}\n", .{importMessage(e)});
            return null;
        };
        try w.print("imported {s}\n", .{new_sid});
        return new_sid;
    }
    try w.writeAll("usage: /checkpoint export [file] | /checkpoint import <file>\n");
    return null;
}

fn importMessage(e: checkpoint.Error) []const u8 {
    return switch (e) {
        error.SessionExists => "that session already exists in this store",
        error.NotACheckpoint => "not an oi checkpoint",
        error.NoSessionId => "the checkpoint has no session id",
        error.NoSession => "no such session",
        error.NotFound => "not found",
        error.Sqlite => "store error",
        error.OutOfMemory => "out of memory",
    };
}