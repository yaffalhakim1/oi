//! OpenTunnel bridge wire format.
//!
//! Two kinds of WebSocket messages cross the bridge:
//!
//! - text: a JSON control message with a `type` string,
//! - binary: a 4-byte big-endian connection id followed by payload bytes.
//!
//! Payloads are at most 32 KiB. Unknown control types and unknown fields must
//! be ignored, so this module parses only what it acts on and never rejects a
//! message for carrying extra fields.
//!
//! Sources: `_research\opentunnel\docs\protocol.md` (frames, control messages,
//! limits) and `spec\vectors\frames.json`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const json = @import("../json.zig");

/// A data frame carries a connection id and at most this many payload bytes.
pub const max_payload = 32 * 1024;

/// Before `attach` the server rejects messages larger than this.
pub const max_pre_attach = 64 * 1024;

pub const conn_prefix = 4;

/// Splits a binary frame into its connection id and payload. Returns error.Short
/// when the frame cannot hold the id, error.TooBig when the payload exceeds the
/// protocol limit.
pub const Data = struct { conn: u32, payload: []const u8 };

pub fn splitData(frame: []const u8) error{ Short, TooBig }!Data {
    if (frame.len < conn_prefix) return error.Short;
    const payload = frame[conn_prefix..];
    if (payload.len > max_payload) return error.TooBig;
    const conn = std.mem.readInt(u32, frame[0..4], .big);
    return .{ .conn = conn, .payload = payload };
}

/// Writes `conn` and `payload` into `dest`, which must hold 4 + payload.len.
pub fn writeData(dest: []u8, conn: u32, payload: []const u8) error{Short}![]u8 {
    if (dest.len < conn_prefix + payload.len) return error.Short;
    std.mem.writeInt(u32, dest[0..4], conn, .big);
    @memcpy(dest[conn_prefix .. conn_prefix + payload.len], payload);
    return dest[0 .. conn_prefix + payload.len];
}

pub const Control = struct {
    type: []const u8,
    /// The first of `session`/`reason`/`code`/`token`/`sni`/`message` that is
    /// present. Kept for convenience; prefer the explicit fields below.
    text: []const u8 = "",
    /// `attached`: the service's session id. Never a hostname.
    session: []const u8 = "",
    /// `open`: the SNI the visitor asked for.
    sni: []const u8 = "",
    /// `attach_error`, `reset`: the reason code.
    code: []const u8 = "",
    /// `drain`: why the service is draining.
    reason: []const u8 = "",
    /// ping/pong: the echoed millisecond stamp.
    time_sent: i64 = 0,
    /// open/end/reset: the connection id.
    conn: i64 = -1,
    heartbeat_ms: i64 = 0,
    idle_timeout_ms: i64 = 0,
    /// attach: offered routes.
    routes: []const []const u8 = &.{},
};

/// Parses a control message. Returns null for anything that is not a JSON
/// object with a string `type`; the caller closes the session in that case
/// (protocol close code 1008).
pub fn parseControl(a: Allocator, text: []const u8) ?Control {
    const v = json.parseOrNull(a, text) orelse return null;
    const type_name = json.str(v, "type");
    if (type_name.len == 0) return null;
    var routes: std.ArrayList([]const u8) = .empty;
    for (json.arr(v, "routes")) |r| {
        if (json.asStr(r)) |s| routes.append(a, s) catch break;
    }
    return .{
        .type = a.dupe(u8, type_name) catch return null,
        .text = a.dupe(u8, firstString(v)) catch return null,
        .session = a.dupe(u8, json.str(v, "session")) catch return null,
        .sni = a.dupe(u8, json.str(v, "sni")) catch return null,
        .code = a.dupe(u8, json.str(v, "code")) catch return null,
        .reason = a.dupe(u8, json.str(v, "reason")) catch return null,
        .time_sent = json.int(v, "time_sent"),
        .conn = connOr(v),
        .heartbeat_ms = json.int(v, "heartbeat_ms"),
        .idle_timeout_ms = json.int(v, "idle_timeout_ms"),
        .routes = routes.items,
    };
}

/// The connection id of a control message, or -1 when it carries none.
fn connOr(v: json.Value) i64 {
    if (json.get(v, "conn") == null) return -1;
    return json.int(v, "conn");
}

fn firstString(v: json.Value) []const u8 {    const keys = [_][]const u8{ "session", "reason", "code", "token", "sni", "message" };
    for (keys) |k| {
        const s = json.str(v, k);
        if (s.len > 0) return s;
    }
    return "";
}

/// The `attach` message a client sends first, within 10 seconds of the upgrade.
pub fn attachJson(a: Allocator, token: []const u8, routes: []const []const u8, version: []const u8, max_conns: u32) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    try w.writeAll("{\"type\":\"attach\",\"token\":");
    try w.print("{f}", .{json.fmtString(token)});
    try w.writeAll(",\"transport\":\"ws\",\"routes\":[");
    for (routes, 0..) |r, i| {
        if (i > 0) try w.writeByte(',');
        try w.print("{f}", .{json.fmtString(r)});
    }
    try w.print("],\"client\":{{\"version\":{f},\"max_conns\":{d}}}}}", .{ json.fmtString(version), max_conns });
    return aw.written();
}

pub fn pingJson(a: Allocator, time_sent: i64) ![]u8 {
    return std.fmt.allocPrint(a, "{{\"type\":\"ping\",\"time_sent\":{d}}}", .{time_sent});
}

pub fn pongJson(a: Allocator, time_sent: i64) ![]u8 {
    return std.fmt.allocPrint(a, "{{\"type\":\"pong\",\"time_sent\":{d}}}", .{time_sent});
}

pub fn endJson(a: Allocator, conn: u32) ![]u8 {
    return std.fmt.allocPrint(a, "{{\"type\":\"end\",\"conn\":{d}}}", .{conn});
}

pub fn resetJson(a: Allocator, conn: u32, code: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "{{\"type\":\"reset\",\"conn\":{d},\"code\":{f}}}", .{ conn, json.fmtString(code) });
}

// ---- tests -------------------------------------------------------------------------

const testing = std.testing;

test "a data frame round trips its connection id and payload" {
    var buf: [64]u8 = undefined;
    const frame = try writeData(&buf, 0x01020304, "hello");
    try testing.expectEqual(@as(usize, 9), frame.len);
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4 }, frame[0..4]);
    const got = try splitData(frame);
    try testing.expectEqual(@as(u32, 0x01020304), got.conn);
    try testing.expectEqualStrings("hello", got.payload);
}

test "a frame shorter than the connection id is refused" {
    try testing.expectError(error.Short, splitData(&.{}));
    try testing.expectError(error.Short, splitData(&.{ 1, 2, 3 }));
}

test "a payload over 32 KiB is refused" {
    const big = try testing.allocator.alloc(u8, conn_prefix + max_payload + 1);
    defer testing.allocator.free(big);
    @memset(big, 0);
    try testing.expectError(error.TooBig, splitData(big));
    try testing.expectError(error.TooBig, splitData(big[0 .. conn_prefix + max_payload + 1]));
}

test "control messages parse the fields the client acts on" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const attached = parseControl(a, "{\"type\":\"attached\",\"session\":\"s1\",\"routes\":[\"@\"],\"heartbeat_ms\":15000,\"idle_timeout_ms\":45000}") orelse return error.TestExpectedControl;
    try testing.expectEqualStrings("attached", attached.type);
    try testing.expectEqualStrings("s1", attached.text);
    try testing.expectEqual(@as(i64, 15000), attached.heartbeat_ms);
    try testing.expectEqual(@as(i64, 45000), attached.idle_timeout_ms);
    try testing.expectEqual(@as(usize, 1), attached.routes.len);
    try testing.expectEqualStrings("@", attached.routes[0]);

    const open = parseControl(a, "{\"type\":\"open\",\"conn\":7,\"peer\":\"1.2.3.4:5\",\"sni\":\"x.opentunnel.xyz\",\"alpn\":\"\"}") orelse return error.TestExpectedControl;
    try testing.expectEqual(@as(i64, 7), open.conn);
    try testing.expectEqualStrings("x.opentunnel.xyz", open.text);

    const err_msg = parseControl(a, "{\"type\":\"attach_error\",\"code\":\"bad_token\"}") orelse return error.TestExpectedControl;
    try testing.expectEqualStrings("bad_token", err_msg.text);
}

test "unknown fields and types are tolerated" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = parseControl(a, "{\"type\":\"future_thing\",\"when\":123}") orelse return error.TestExpectedControl;
    try testing.expectEqualStrings("future_thing", c.type);
    try testing.expectEqual(@as(i64, -1), c.conn);
    try testing.expect(parseControl(a, "not json") == null);
    try testing.expect(parseControl(a, "{\"no_type\":1}") == null);
}

test "attach, ping, pong, end and reset encode as the server expects" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const attach = try attachJson(a, "tok", &.{ "@", "api" }, "0.1.0", 32);
    try testing.expectEqualStrings("{\"type\":\"attach\",\"token\":\"tok\",\"transport\":\"ws\",\"routes\":[\"@\",\"api\"],\"client\":{\"version\":\"0.1.0\",\"max_conns\":32}}", attach);
    try testing.expectEqualStrings("{\"type\":\"ping\",\"time_sent\":5}", try pingJson(a, 5));
    try testing.expectEqualStrings("{\"type\":\"pong\",\"time_sent\":5}", try pongJson(a, 5));
    try testing.expectEqualStrings("{\"type\":\"end\",\"conn\":9}", try endJson(a, 9));
    try testing.expectEqualStrings("{\"type\":\"reset\",\"conn\":9,\"code\":\"upstream_io_error\"}", try resetJson(a, 9, "upstream_io_error"));
}
