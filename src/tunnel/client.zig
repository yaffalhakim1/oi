//! The client side of the bridge: a TLS connection to the hosted service, an
//! HTTP upgrade to WebSocket, and a `ws.Conn` on top.
//!
//! `std.http.Client` owns the TLS handshake, the system root certificates and
//! the request framing, so the upgrade goes through it and we take the
//! connection over once the 101 arrives. Writing the request by hand was tried
//! first and the service closed the socket; every byte below is what its own
//! HTTP path sends.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const ws = @import("ws.zig");

pub const default_port: u16 = 443;

pub const OpenError = error{
    ConnectFailed,
    BadStatus,
    OutOfMemory,
    Io,
};

pub const Connection = struct {
    a: Allocator,
    io: Io,
    client: std.http.Client,
    conn: *std.http.Client.Connection,
    ws: ws.Conn,

    pub fn close(self: *Connection) void {
        self.ws.closed = true;
        self.conn.closing = true;
        // The HTTP client cannot be deinitialised while its pool still holds
        // this connection, and the tunnel keeps it for the session's lifetime.
        // The process owns it from here.
    }

    pub fn sendText(self: *Connection, a: Allocator, text: []const u8) !void {
        return self.ws.sendText(a, text);
    }

    pub fn sendBinary(self: *Connection, a: Allocator, data: []const u8) !void {
        return self.ws.sendBinary(a, data);
    }
};

/// Connects, upgrades, and takes the socket. The caller closes the result.
pub fn open(a: Allocator, io: Io, api_host: []const u8, id: []const u8) OpenError!*Connection {
    const self = a.create(Connection) catch return error.OutOfMemory;
    self.* = .{
        .a = a,
        .io = io,
        .client = .{ .allocator = a, .io = io },
        .conn = undefined,
        .ws = undefined,
    };

    const path = bridgePath(a, id) catch return error.OutOfMemory;
    defer a.free(path);
    const url = std.fmt.allocPrint(a, "https://{s}{s}", .{ api_host, path }) catch return error.OutOfMemory;
    defer a.free(url);
    const uri = std.Uri.parse(url) catch return error.ConnectFailed;

    var key_raw: [16]u8 = undefined;
    io.random(&key_raw);
    var key_buf: [std.base64.standard.Encoder.calcSize(16)]u8 = undefined;
    const key = std.base64.standard.Encoder.encode(&key_buf, &key_raw);

    const headers = [_]std.http.Header{
        .{ .name = "upgrade", .value = "websocket" },
        .{ .name = "connection", .value = "Upgrade" },
        .{ .name = "sec-websocket-key", .value = key },
        .{ .name = "sec-websocket-version", .value = "13" },
        .{ .name = "sec-websocket-protocol", .value = ws.subprotocol },
        .{ .name = "user-agent", .value = "opentunnel-sdk/oi" },
    };

    var req = self.client.request(.GET, uri, .{ .extra_headers = &headers }) catch |e| {
        std.debug.print("oi tunnel: upgrade request failed ({s})\n", .{@errorName(e)});
        return error.ConnectFailed;
    };
    req.sendBodiless() catch |e| {
        std.debug.print("oi tunnel: cannot send the upgrade ({s})\n", .{@errorName(e)});
        return error.Io;
    };
    var redirect_buf: [4096]u8 = undefined;
    const resp = req.receiveHead(&redirect_buf) catch |e| {
        std.debug.print("oi tunnel: no upgrade response ({s})\n", .{@errorName(e)});
        return error.Io;
    };
    if (resp.head.status != .switching_protocols) {
        std.debug.print("oi tunnel: service answered {d}, not 101\n", .{@intFromEnum(resp.head.status)});
        return error.BadStatus;
    }
    const conn = req.connection orelse return error.BadStatus;
    // Keep the socket: the request must not release or drain it.
    req.connection = null;

    std.debug.print("oi tunnel: upgraded (101), taking the socket\n", .{});
    self.conn = conn;
    self.ws = .{ .io = io, .reader = conn.reader(), .writer = conn.writer(), .flush_chain = &conn.stream_writer.interface };
    return self;
}
/// The path a bridge attaches to.
pub fn bridgePath(a: Allocator, id: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "/api/tunnel/{s}/connect", .{id});
}

