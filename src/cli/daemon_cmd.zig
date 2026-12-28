//! Slash commands that talk to the local daemon over HTTP: paired device
//! tokens and daemon shell jobs. The daemon record is the same one /pair uses;
//! these commands never start a daemon.

const std = @import("std");
const oi = @import("oi");
const commands = @import("commands.zig");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const util = oi.util;
const json = oi.json;
const daemon = oi.api.daemon;

const Info = struct { port: u16, token: []const u8 };

fn info(k: *oi.Kernel, a: Allocator, w: *Io.Writer) !?Info {
    const found = daemon.read(a, k.io, k.cfg.data_dir) orelse {
        try w.writeAll("no daemon is running. Start one with `oi service start`.\n");
        return null;
    };
    if (!daemon.alive(k.io, found.port) or !daemon.ours(a, k.io, found)) {
        try w.writeAll("the daemon record is stale or another oi daemon holds the port. Start one with `oi service start`.\n");
        return null;
    }
    return .{ .port = found.port, .token = found.token };
}

pub fn tokensCmd(k: *oi.Kernel, a: Allocator, w: *Io.Writer, rest: []const u8) !void {
    const inf = (try info(k, a, w)) orelse return;
    var words = std.mem.tokenizeAny(u8, rest, " \t\r\n");
    const verb = words.next() orelse "";
    if (verb.len == 0) return listTokens(k, a, w, inf);
    if (!std.mem.eql(u8, verb, "revoke")) return w.writeAll("usage: /tokens [revoke <id>]\n");
    const id = words.next() orelse return w.writeAll("usage: /tokens [revoke <id>]\n");
    const path = try std.fmt.allocPrint(a, "/v1/tokens/{s}", .{id});
    const res = daemon.request(a, k.io, inf.port, "DELETE", path, inf.token, "") orelse {
        try w.writeAll("the daemon is not answering\n");
        return;
    };
    if (res.status != 200) {
        try w.print("revoke failed with HTTP {d}\n", .{res.status});
        return;
    }
    try w.print("revoked {s}\n", .{id});
}

fn listTokens(k: *oi.Kernel, a: Allocator, w: *Io.Writer, inf: Info) !void {
    const res = daemon.request(a, k.io, inf.port, "GET", "/v1/tokens", inf.token, "") orelse {
        try w.writeAll("the daemon is not answering\n");
        return;
    };
    if (res.status != 200) {
        try w.print("the daemon answered HTTP {d}\n", .{res.status});
        return;
    }
    const v = json.parseOrNull(a, res.body) orelse {
        try w.writeAll("unexpected reply from the daemon\n");
        return;
    };
    const list = json.arr(v, "tokens");
    if (list.len == 0) {
        try w.writeAll("no paired devices\n");
        return;
    }
    for (list) |item| {
        if (item != .object) continue;
        var day: [10]u8 = undefined;
        const revoked = json.int(item, "revoked_ns") != 0;
        try w.print("{s}  {s}  {s}  {s}\n", .{
            json.str(item, "id"),
            commands.formatDate(&day, json.int(item, "created_ns")),
            util.firstLine(json.str(item, "name"), 30),
            if (revoked) "revoked" else "active",
        });
    }
}

pub fn shellRun(k: *oi.Kernel, a: Allocator, w: *Io.Writer, command: []const u8) !void {
    if (command.len == 0) return w.writeAll("usage: /shells run <command>\n");
    const inf = (try info(k, a, w)) orelse return;
    const q = try percentEncode(a, k.cfg.cwd);
    const path = try std.fmt.allocPrint(a, "/v1/shell?cwd={s}", .{q});
    const body = try std.fmt.allocPrint(a, "{{\"command\":{f}}}", .{json.fmtString(command)});
    const res = daemon.request(a, k.io, inf.port, "POST", path, inf.token, body) orelse {
        try w.writeAll("the daemon is not answering\n");
        return;
    };
    if (res.status != 201) {
        try w.print("shell failed with HTTP {d}\n", .{res.status});
        return;
    }
    const v = json.parseOrNull(a, res.body) orelse {
        try w.writeAll("unexpected reply from the daemon\n");
        return;
    };
    try w.print("started {s} (pid {d}) · output {s}\n", .{
        json.str(v, "shell_id"), json.int(v, "pid"), json.str(v, "path"),
    });
}

pub fn shellOutput(k: *oi.Kernel, a: Allocator, w: *Io.Writer, id: []const u8) !void {
    if (id.len == 0) return w.writeAll("usage: /shells output <id>\n");
    const inf = (try info(k, a, w)) orelse return;
    var after: i64 = 0;
    var pages: usize = 0;
    var any = false;
    while (pages < 8) : (pages += 1) {
        const path = try std.fmt.allocPrint(a, "/v1/shell/{s}/output?after={d}&max=262144", .{ id, after });
        const res = daemon.request(a, k.io, inf.port, "GET", path, inf.token, "") orelse {
            try w.writeAll("the daemon is not answering\n");
            return;
        };
        if (res.status != 200) {
            try w.print("output failed with HTTP {d}\n", .{res.status});
            return;
        }
        const v = json.parseOrNull(a, res.body) orelse {
            try w.writeAll("unexpected reply from the daemon\n");
            return;
        };
        const data = json.str(v, "data");
        if (data.len > 0) {
            try w.writeAll(data);
            any = true;
        }
        const next = json.int(v, "next");
        if (json.boolean(v, "eof") or next <= after) break;
        after = next;
    }
    if (!any) try w.writeAll("(no output yet)\n");
}

/// Returns true when the daemon had the job and stopped it.
pub fn shellKill(k: *oi.Kernel, a: Allocator, w: *Io.Writer, id: []const u8) !bool {
    const found = daemon.read(a, k.io, k.cfg.data_dir) orelse return false;
    if (!daemon.alive(k.io, found.port)) return false;
    const path = try std.fmt.allocPrint(a, "/v1/shell/{s}", .{id});
    const res = daemon.request(a, k.io, found.port, "DELETE", path, found.token, "") orelse return false;
    if (res.status != 200) return false;
    try w.print("stopped {s}\n", .{id});
    return true;
}

/// Daemon shell jobs as text, or null when the daemon is absent or has none.
pub fn shellListText(k: *oi.Kernel, a: Allocator) ?[]const u8 {
    const found = daemon.read(a, k.io, k.cfg.data_dir) orelse return null;
    if (!daemon.alive(k.io, found.port)) return null;
    const res = daemon.request(a, k.io, found.port, "GET", "/v1/shell", found.token, "") orelse return null;
    if (res.status != 200) return null;
    const v = json.parseOrNull(a, res.body) orelse return null;
    const list = json.arr(v, "shells");
    if (list.len == 0) return null;
    var out: Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    w.writeAll("daemon shells:\n") catch return null;
    for (list) |item| {
        if (item != .object) continue;
        const status = json.str(item, "status");
        if (std.mem.eql(u8, status, "exited")) {
            w.print("  {s}  exited {d}  {s}\n", .{
                json.str(item, "shell_id"), json.int(item, "exit"), util.firstLine(json.str(item, "command"), 100),
            }) catch return null;
        } else {
            w.print("  {s}  {s}  {s}\n", .{
                json.str(item, "shell_id"), status, util.firstLine(json.str(item, "command"), 100),
            }) catch return null;
        }
    }
    return out.written();
}

fn percentEncode(a: Allocator, s: []const u8) ![]u8 {
    const hex = "0123456789ABCDEF";
    var out: std.ArrayList(u8) = .empty;
    for (s) |c| {
        const safe = std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.' or c == '~' or c == '/' or c == ':';
        if (safe) {
            try out.append(a, c);
        } else {
            try out.append(a, '%');
            try out.append(a, hex[c >> 4]);
            try out.append(a, hex[c & 15]);
        }
    }
    return out.items;
}