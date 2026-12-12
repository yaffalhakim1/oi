//! Daemon discovery and lifecycle.
//!
//! `oi` must leave a server running after the terminal closes, and a second
//! `oi` must reuse it instead of starting another. The contract is one file,
//! `serve.json`, in the data directory:
//!
//! ```json
//! {"url":"http://127.0.0.1:4096","token":"...","pid":1234,"port":4096}
//! ```
//!
//! A pid is trusted only when the port it claims answers `GET /health`. That
//! avoids two classic bugs: a stale file after a crash, and a recycled pid
//! belonging to an unrelated process.
//!
//! This module does I/O only: read, write, probe. Deciding what to do (spawn,
//! print, wait) belongs to the caller.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const json = @import("../json.zig");
const util = @import("../util.zig");
const builtin = @import("builtin");

/// Largest file this module reads or writes. A serve record is tiny; anything
/// bigger is not ours.
pub const max_file = 4096;

pub const Info = struct {
    url: []const u8 = "",
    token: []const u8 = "",
    pid: u32 = 0,
    port: u16 = 0,
};

/// Reads `serve.json`. Returns null when the file is missing, unparsable, or
/// names an impossible port, so a corrupt record means "no daemon", never a
/// crash. Slices are owned by `a`.
pub fn read(a: Allocator, io: Io, data_dir: []const u8) ?Info {
    const path = util.join(a, &.{ data_dir, "serve.json" }) catch return null;
    var buf: [max_file]u8 = @splat(0);
    const f = Io.Dir.cwd().openFile(io, path, .{}) catch return null;
    defer f.close(io);
    const n = f.readPositionalAll(io, &buf, 0) catch return null;
    if (n == 0) return null;
    const v = json.parseOrNull(a, std.mem.trim(u8, buf[0..n], " \t\r\n")) orelse return null;
    const port_raw = json.int(v, "port");
    if (port_raw <= 0 or port_raw > 65535) return null;
    return .{
        .url = a.dupe(u8, json.str(v, "url")) catch return null,
        .token = a.dupe(u8, json.str(v, "token")) catch return null,
        .pid = @intCast(@max(0, json.int(v, "pid"))),
        .port = @intCast(port_raw),
    };
}

/// Writes `serve.json` through a temporary file, so a reader never sees half a
/// document. The record is owner-only on POSIX.
pub fn write(a: Allocator, io: Io, data_dir: []const u8, info: Info) !void {
    const text = try std.fmt.allocPrint(a, "{{\"url\":{f},\"token\":{f},\"pid\":{d},\"port\":{d}}}", .{
        json.fmtString(info.url), json.fmtString(info.token), info.pid, info.port,
    });
    const dir = Io.Dir.cwd();
    dir.createDirPath(io, data_dir) catch {};
    const tmp = try std.fmt.allocPrint(a, "{s}/serve.json.tmp", .{data_dir});
    const final = try std.fmt.allocPrint(a, "{s}/serve.json", .{data_dir});
    const perms: Io.File.Permissions = if (builtin.os.tag == .windows) .default_file else .fromMode(0o600);
    {
        const f = try dir.createFile(io, tmp, .{ .permissions = perms });
        defer f.close(io);
        try f.writeStreamingAll(io, text);
    }
    dir.rename(tmp, dir, final, io) catch |e| switch (e) {
        // Windows refuses a rename over a file another process holds open.
        error.CrossDevice, error.AccessDenied, error.FileBusy => {
            const f = try dir.createFile(io, final, .{ .permissions = perms, .truncate = true });
            defer f.close(io);
            try f.writeStreamingAll(io, text);
        },
        else => return e,
    };
}

/// Removes `serve.json`, ignoring a missing file.
pub fn clear(a: Allocator, io: Io, data_dir: []const u8) void {
    const path = std.fmt.allocPrint(a, "{s}/serve.json", .{data_dir}) catch return;
    Io.Dir.cwd().deleteFile(io, path) catch {};
}

/// True when something answers `GET /health` with 200 on this loopback port.
/// The connect fails at once when nothing listens, so a dead port costs nothing.
pub fn alive(io: Io, port: u16) bool {
    const addr: Io.net.IpAddress = .{ .ip4 = .loopback(port) };
    var stream = addr.connect(io, .{ .mode = .stream }) catch return false;
    defer stream.close(io);

    var out_buf: [256]u8 = undefined;
    var w = stream.writer(io, &out_buf);
    w.interface.writeAll("GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n") catch return false;
    w.interface.flush() catch return false;

    var in_buf: [512]u8 = undefined;
    var r = stream.reader(io, &in_buf);
    var dest: [512]u8 = undefined;
    const n = r.interface.readSliceShort(&dest) catch return false;
    if (n < 12) return false;
    const head = dest[0..n];
    return std.mem.startsWith(u8, head, "HTTP/1.1 200") or
        std.mem.startsWith(u8, head, "HTTP/1.0 200");
}

/// A free loopback port at or above `start`. The scan is bounded so a busy
/// machine cannot spin: 64 attempts, then the caller reports failure.
pub fn pickPort(io: Io, start: u16) ?u16 {
    var port = start;
    var tries: usize = 0;
    while (tries < 64) : (tries += 1) {
        const addr: Io.net.IpAddress = .{ .ip4 = .loopback(port) };
        var server = addr.listen(io, .{ .reuse_address = true }) catch {
            if (port == 65535) return null;
            port += 1;
            continue;
        };
        server.deinit(io);
        return port;
    }
    return null;
}

/// Blocks until the port answers health or the deadline passes. Returns true
/// when the daemon is up.
pub fn waitHealthy(io: Io, port: u16, timeout_ms: u64) bool {
    const start = util.monoMs(io);
    while (util.monoMs(io) - start < @as(i64, @intCast(timeout_ms))) {
        if (alive(io, port)) return true;
        std.Io.sleep(io, .fromMilliseconds(50), .awake) catch return false;
    }
    return alive(io, port);
}

pub const Response = struct {
    status: u16,
    /// The decoded body, owned by the allocator passed to `request`.
    body: []u8,
};

/// One HTTP/1.1 exchange over loopback, for the CLI. Deliberately tiny: no
/// redirects, no TLS, one request per connection, `Connection: close`.
/// Returns null on any transport failure, so callers report "daemon is not
/// answering" instead of an internal error.
pub fn request(a: Allocator, io: Io, port: u16, method: []const u8, path: []const u8, bearer: []const u8, body: []const u8) ?Response {
    const addr: Io.net.IpAddress = .{ .ip4 = .loopback(port) };
    var stream = addr.connect(io, .{ .mode = .stream }) catch return null;
    defer stream.close(io);

    const head = std.fmt.allocPrint(a, "{s} {s} HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nConnection: close\r\nAuthorization: Bearer {s}\r\nContent-Length: {d}\r\nContent-Type: application/json\r\n\r\n", .{
        method, path, port, bearer, body.len,
    }) catch return null;

    var out_buf: [1024]u8 = undefined;
    var w = stream.writer(io, &out_buf);
    w.interface.writeAll(head) catch return null;
    w.interface.writeAll(body) catch return null;
    w.interface.flush() catch return null;

    var in_buf: [4096]u8 = undefined;
    var r = stream.reader(io, &in_buf);
    var all: std.ArrayList(u8) = .empty;
    var dest: [4096]u8 = undefined;
    while (true) {
        const n = r.interface.readSliceShort(&dest) catch break;
        if (n == 0) break;
        all.appendSlice(a, dest[0..n]) catch return null;
        if (all.items.len > 1024 * 1024) break; // a pair record is tiny
    }
    const raw = all.items;

    const head_end = std.mem.find(u8, raw, "\r\n\r\n") orelse return null;
    const header_block = raw[0..head_end];
    var payload = raw[head_end + 4 ..];

    var status: u16 = 0;
    if (std.mem.startsWith(u8, header_block, "HTTP/1.")) {
        const space = std.mem.findScalar(u8, header_block, ' ') orelse return null;
        const rest = header_block[space + 1 ..];
        const sp2 = std.mem.findScalar(u8, rest, ' ') orelse rest.len;
        status = std.fmt.parseInt(u16, rest[0..sp2], 10) catch 0;
    }
    if (std.ascii.findIgnoreCase(header_block, "transfer-encoding: chunked") != null) {
        payload = unchunk(a, payload) orelse return null;
    }
    return .{ .status = status, .body = a.dupe(u8, payload) catch return null };
}

/// Decodes a chunked body. Returns null on a malformed frame.
fn unchunk(a: Allocator, raw: []const u8) ?[]u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < raw.len) {
        const line_end = std.mem.find(u8, raw[i..], "\r\n") orelse return null;
        const size_text = std.mem.trim(u8, raw[i .. i + line_end], " \t");
        const semi = std.mem.findScalar(u8, size_text, ';') orelse size_text.len;
        const size = std.fmt.parseInt(usize, size_text[0..semi], 16) catch return null;
        i += line_end + 2;
        if (size == 0) break;
        if (i + size > raw.len) return null;
        out.appendSlice(a, raw[i .. i + size]) catch return null;
        i += size;
        if (i + 1 < raw.len and raw[i] == '\r' and raw[i + 1] == '\n') i += 2;
    }
    return out.items;
}

const testing = std.testing;

test "read rejects a missing directory and a corrupt file" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testing.io;
    try testing.expect(read(a, io, "Z:\\definitely\\missing\\dir") == null);

    const dir = "zig-cache-test-daemon-corrupt";
    defer Io.Dir.cwd().deleteTree(io, dir) catch {};
    try Io.Dir.cwd().createDirPath(io, dir);
    const f = try Io.Dir.cwd().createFile(io, dir ++ "/serve.json", .{});
    try f.writeStreamingAll(io, "{not json");
    f.close(io);
    try testing.expect(read(a, io, dir) == null);
}

test "write then read round trips, and clear removes it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testing.io;
    const dir = "zig-cache-test-daemon";
    defer Io.Dir.cwd().deleteTree(io, dir) catch {};

    const info: Info = .{ .url = "http://127.0.0.1:4096", .token = "abc", .pid = 42, .port = 4096 };
    try write(a, io, dir, info);
    const got = read(a, io, dir) orelse return error.TestExpectedInfo;
    try testing.expectEqualStrings(info.url, got.url);
    try testing.expectEqualStrings(info.token, got.token);
    try testing.expectEqual(@as(u32, 42), got.pid);
    try testing.expectEqual(@as(u16, 4096), got.port);

    write(a, io, dir, .{ .url = "u", .token = "t", .pid = 7, .port = 4097 }) catch return error.TestUnexpectedResult;
    const second = read(a, io, dir) orelse return error.TestExpectedInfo;
    try testing.expectEqual(@as(u16, 4097), second.port);

    clear(a, io, dir);
    try testing.expect(read(a, io, dir) == null);
    clear(a, io, dir); // second clear is a no-op
}

test "alive is false on a closed port" {
    const io = testing.io;
    try testing.expect(!alive(io, 45317));
}

test "pickPort returns a port at or above the hint" {
    const io = testing.io;
    const p = pickPort(io, 45300) orelse return error.TestExpectedPort;
    try testing.expect(p >= 45300);
    try testing.expect(!alive(io, p));
}
