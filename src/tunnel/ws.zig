//! RFC 6455 WebSocket, client side only.
//!
//! The OpenTunnel bridge is a WebSocket that carries
//! `Sec-WebSocket-Protocol: opentunnel`, text frames with JSON control messages
//! and binary frames with connection data. There are no extensions and no
//! compression.
//!
//! The framing is written as pure functions so it can be tested without a
//! socket: `encodeFrame`, `parseHeader`, `applyMask`. `Conn` layers the
//! handshake and the read/write loop over any `std.Io.Reader`/`Writer`, which
//! is what the TLS bridge supplies.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The subprotocol the bridge runs over. A future breaking change would add
/// `opentunnel.v2`, offered first.
pub const subprotocol = "opentunnel";

/// The RFC 6455 handshake magic.
pub const handshake_guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

/// Control frames carry at most this many bytes.
pub const max_control_payload = 125;

/// A message larger than this is refused: the bridge never sends more than a
/// 32 KiB data payload plus 4 bytes of connection id.
pub const max_message = 64 * 1024;

pub const Opcode = enum(u4) {
    cont = 0x0,
    text = 0x1,
    binary = 0x2,
    close = 0x8,
    ping = 0x9,
    pong = 0xa,

    pub fn isControl(self: Opcode) bool {
        return @intFromEnum(self) >= 0x8;
    }
};

pub const Header = struct {
    fin: bool,
    opcode: Opcode,
    masked: bool,
    len: u64,
    /// Total header bytes, including the 4-byte mask when present.
    header_len: usize,
    mask: [4]u8 = .{ 0, 0, 0, 0 },
};

/// Builds one frame. A client must mask every frame it sends, so `mask` is
/// required; pass the caller's random key.
pub fn encodeFrame(a: Allocator, opcode: Opcode, payload: []const u8, mask: [4]u8) ![]u8 {
    if (opcode.isControl() and payload.len > max_control_payload) return error.ControlTooBig;
    // The limit applies to the message, not to the frame: the header adds 2 to
    // 14 bytes.
    if (payload.len > max_message) return error.MessageTooBig;
    var len_bytes: usize = 0;
    var ext: [9]u8 = undefined;
    if (payload.len <= 125) {
        ext[0] = @intCast(payload.len);
        len_bytes = 1;
    } else if (payload.len <= 0xffff) {
        ext[0] = 126;
        std.mem.writeInt(u16, ext[1..3], @intCast(payload.len), .big);
        len_bytes = 3;
    } else {
        ext[0] = 127;
        std.mem.writeInt(u64, ext[1..9], @intCast(payload.len), .big);
        len_bytes = 9;
    }
    const total = 1 + len_bytes + 4 + payload.len;
    const out = try a.alloc(u8, total);
    out[0] = 0x80 | @as(u8, @intFromEnum(opcode));
    // byte 1 carries the mask bit and the 7-bit length (or the 126/127 marker)
    out[1] = 0x80 | ext[0];
    @memcpy(out[2 .. 1 + len_bytes], ext[1..len_bytes]);
    var i = 1 + len_bytes;
    @memcpy(out[i .. i + 4], &mask);
    i += 4;
    for (payload, 0..) |c, j| out[i + j] = c ^ mask[j % 4];
    return out;
}

/// Parses a frame header. Returns null when `buf` does not hold a whole header
/// yet, so the caller can read more. A server frame is unmasked; a masked one is
/// accepted too (a proxy may echo it) but never required.
pub fn parseHeader(buf: []const u8) error{ BadFrame, ReservedBits }!?Header {
    if (buf.len < 2) return null;
    const b0 = buf[0];
    if (b0 & 0x70 != 0) return error.ReservedBits;
    const fin = b0 & 0x80 != 0;
    const opcode: Opcode = switch (b0 & 0x0f) {
        0x0 => .cont,
        0x1 => .text,
        0x2 => .binary,
        0x8 => .close,
        0x9 => .ping,
        0xa => .pong,
        else => return error.BadFrame,
    };
    const masked = buf[1] & 0x80 != 0;
    const len7: u64 = buf[1] & 0x7f;
    var len = len7;
    var i: usize = 2;
    if (len7 == 126) {
        if (buf.len < 4) return null;
        len = std.mem.readInt(u16, buf[2..4], .big);
        i = 4;
    } else if (len7 == 127) {
        if (buf.len < 10) return null;
        len = std.mem.readInt(u64, buf[2..10], .big);
        if (len > std.math.maxInt(i64)) return error.BadFrame;
        i = 10;
    }
    if (opcode.isControl() and len > max_control_payload) return error.BadFrame;
    if (len > max_message) return error.BadFrame;
    var mask: [4]u8 = .{ 0, 0, 0, 0 };
    if (masked) {
        if (buf.len < i + 4) return null;
        @memcpy(&mask, buf[i .. i + 4]);
        i += 4;
    }
    if (len > std.math.maxInt(usize) or i + @as(usize, @intCast(len)) < i) return error.BadFrame;
    return .{ .fin = fin, .opcode = opcode, .masked = masked, .len = len, .header_len = i, .mask = mask };
}

/// XORs `data` in place with a repeating 4-byte key.
pub fn applyMask(data: []u8, mask: [4]u8) void {
    for (data, 0..) |*b, i| b.* ^= mask[i % 4];
}

/// `Sec-WebSocket-Accept` for a client key: base64(SHA1(key + GUID)).
pub fn acceptKey(a: Allocator, key: []const u8) ![]u8 {
    var sha: [20]u8 = undefined;
    var h = std.crypto.hash.Sha1.init(.{});
    h.update(key);
    h.update(handshake_guid);
    h.final(&sha);
    const out = try a.alloc(u8, std.base64.standard.Encoder.calcSize(sha.len));
    _ = std.base64.standard.Encoder.encode(out, &sha);
    return out;
}

/// Checks the server's 101 response for this key. Returns an error naming the
/// first thing that is wrong, so a failed attach is never silent.
pub fn checkHandshake(a: Allocator, key: []const u8, response_head: []const u8) error{ BadStatus, BadAccept, BadUpgrade, BadProtocol }!void {
    var first = true;
    var seen_upgrade = false;
    var seen_connection = false;
    var seen_protocol = false;
    var seen_accept_value = false;
    var lines = std.mem.splitSequence(u8, response_head, "\r\n");
    while (lines.next()) |line| {
        if (first) {
            first = false;
            if (!std.mem.startsWith(u8, line, "HTTP/1.1 101")) return error.BadStatus;
            continue;
        }
        if (line.len == 0) continue;
        const colon = std.mem.findScalar(u8, line, ':') orelse continue;
        const name = std.mem.trim(u8, line[0..colon], " \t");
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(name, "upgrade")) {
            seen_upgrade = std.ascii.findIgnoreCase(value, "websocket") != null;
        } else if (std.ascii.eqlIgnoreCase(name, "connection")) {
            seen_connection = std.ascii.findIgnoreCase(value, "upgrade") != null;
        } else if (std.ascii.eqlIgnoreCase(name, "sec-websocket-accept")) {
            const expected = acceptKey(a, key) catch return error.BadAccept;
            const match = std.mem.eql(u8, expected, value);
            a.free(expected);
            if (!match) return error.BadAccept;
            seen_accept_value = true;
        } else if (std.ascii.eqlIgnoreCase(name, "sec-websocket-protocol")) {
            seen_protocol = std.ascii.eqlIgnoreCase(value, subprotocol);
        }
    }
    if (!seen_upgrade or !seen_connection) return error.BadUpgrade;
    if (!seen_accept_value) return error.BadAccept;
    if (!seen_protocol) return error.BadProtocol;
}

// ---- connection ------------------------------------------------------------------

/// One WebSocket connection over an already-established byte stream: plain for
/// tests, TLS (via `std.http.Client.open`) for the bridge.
pub const Conn = struct {
    io: std.Io,
    reader: *std.Io.Reader,
    writer: *std.Io.Writer,
    /// The layer under the TLS writer. `tls.Client`'s flush only advances its
    /// own buffer, so whatever it writes into (a buffered socket writer) must
    /// be flushed too or bytes never reach the peer.
    flush_chain: ?*std.Io.Writer = null,
    closed: bool = false,

    pub const Message = struct {
        opcode: Opcode,
        payload: []u8,
    };

    /// Sends one frame. Clients must mask, so the key is generated here.
    pub fn send(self: *Conn, a: Allocator, opcode: Opcode, payload: []const u8) !void {
        if (self.closed) return error.Closed;
        var key: [4]u8 = undefined;
        self.io.random(&key);
        const frame = try encodeFrame(a, opcode, payload, key);
        defer a.free(frame);
        try self.writer.writeAll(frame);
        try self.writer.flush();
        if (self.flush_chain) |f| try f.flush();
    }

    pub fn sendText(self: *Conn, a: Allocator, text: []const u8) !void {
        return self.send(a, .text, text);
    }

    pub fn sendBinary(self: *Conn, a: Allocator, data: []const u8) !void {
        return self.send(a, .binary, data);
    }

    /// Reads one whole message, reassembling continuation frames. Control
    /// frames are returned to the caller, which must answer a ping and may
    /// ignore a pong.
    pub fn receive(self: *Conn, a: Allocator) !Message {
        var assembled: std.ArrayList(u8) = .empty;
        errdefer assembled.deinit(a);
        var first = true;
        var first_opcode: Opcode = .text;
        while (true) {
            var head_buf: [14]u8 = undefined;
            try readExact(self.reader, head_buf[0..2]);
            const len7 = head_buf[1] & 0x7f;
            var head_len: usize = 2;
            if (len7 == 126) {
                try readExact(self.reader, head_buf[2..4]);
                head_len = 4;
            } else if (len7 == 127) {
                try readExact(self.reader, head_buf[2..10]);
                head_len = 10;
            }
            if (head_buf[1] & 0x80 != 0) {
                try readExact(self.reader, head_buf[head_len .. head_len + 4]);
                head_len += 4;
            }
            const header = (try parseHeader(head_buf[0..head_len])) orelse return error.BadFrame;
            const payload = try a.alloc(u8, @intCast(header.len));
            errdefer a.free(payload);
            try readExact(self.reader, payload);
            if (header.masked) applyMask(payload, header.mask);

            if (header.opcode.isControl()) {
                if (!first) return error.BadFrame; // a control frame may not interrupt a message
                if (header.opcode == .close) self.closed = true;
                assembled.deinit(a);
                return .{ .opcode = header.opcode, .payload = payload };
            }
            if (first and header.opcode == .cont) return error.BadFrame;
            if (first) first_opcode = header.opcode;
            first = false;
            try assembled.appendSlice(a, payload);
            a.free(payload);
            // A fragmented message keeps its first data opcode; an empty body is
            // still a message of that type, never `.cont`.
            if (header.fin) return .{ .opcode = first_opcode, .payload = assembled.items };
        }
    }

    /// Sends a close frame with a normal-closure code.
    pub fn close(self: *Conn, a: Allocator) void {
        if (self.closed) return;
        self.closed = true;
        var payload: [2]u8 = undefined;
        std.mem.writeInt(u16, &payload, 1000, .big);
        self.send(a, .close, &payload) catch {};
    }
};

/// Reads exactly `dest.len` bytes or fails. A short read means the peer closed
/// mid-frame, which the bridge treats as a broken session.
pub fn readExact(reader: *std.Io.Reader, dest: []u8) !void {
    var got: usize = 0;
    while (got < dest.len) {
        const n = try reader.readSliceShort(dest[got..]);
        if (n == 0) return error.EndOfStream;
        got += n;
    }
}

// ---- tests -------------------------------------------------------------------------

const testing = std.testing;

test "receive reassembles fragments and returns control frames to the caller" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // A server frame is unmasked: fin+text, len, payload.
    var in = std.Io.Reader.fixed(&.{ 0x81, 0x02, 'h', 'i' });
    var out_buf: [64]u8 = undefined;
    var out = std.Io.Writer.fixed(&out_buf);
    var conn: Conn = .{ .io = testing.io, .reader = &in, .writer = &out };
    const msg = try conn.receive(a);
    try testing.expectEqual(Opcode.text, msg.opcode);
    try testing.expectEqualStrings("hi", msg.payload);

    // Fragmented: text "a" without fin, then continuation "b" with fin.
    var in2 = std.Io.Reader.fixed(&.{ 0x01, 0x01, 'a', 0x80, 0x01, 'b' });
    var out2_buf: [64]u8 = undefined;
    var out2 = std.Io.Writer.fixed(&out2_buf);
    var conn2: Conn = .{ .io = testing.io, .reader = &in2, .writer = &out2 };
    const msg2 = try conn2.receive(a);
    try testing.expectEqualStrings("ab", msg2.payload);

    // A ping arrives as its own message.
    var in3 = std.Io.Reader.fixed(&.{ 0x89, 0x00 });
    var out3_buf: [64]u8 = undefined;
    var out3 = std.Io.Writer.fixed(&out3_buf);
    var conn3: Conn = .{ .io = testing.io, .reader = &in3, .writer = &out3 };
    const msg3 = try conn3.receive(a);
    try testing.expectEqual(Opcode.ping, msg3.opcode);
}

test "send masks the frame and flushes it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var in = std.Io.Reader.fixed(&.{});
    var out_buf: [128]u8 = undefined;
    var out = std.Io.Writer.fixed(&out_buf);
    var conn: Conn = .{ .io = testing.io, .reader = &in, .writer = &out };
    try conn.sendText(a, "hello");

    const written = out.buffered();
    try testing.expect(written.len > 5);
    try testing.expectEqual(@as(u8, 0x81), written[0]);
    try testing.expectEqual(@as(u8, 0x85), written[1]); // masked, length 5
    const header = (try parseHeader(written)) orelse return error.TestExpectedHeader;
    const payload = try a.dupe(u8, written[header.header_len..]);
    applyMask(payload, header.mask);
    try testing.expectEqualStrings("hello", payload);
}

test "a truncated frame is an error, not a hang" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var in = std.Io.Reader.fixed(&.{ 0x81, 0x05, 'h' });
    var out_buf: [16]u8 = undefined;
    var out = std.Io.Writer.fixed(&out_buf);
    var conn: Conn = .{ .io = testing.io, .reader = &in, .writer = &out };
    try testing.expectError(error.EndOfStream, conn.receive(a));
}

test "a masked frame round trips through header and mask" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const mask = [4]u8{ 0xde, 0xad, 0xbe, 0xef };
    const frame = try encodeFrame(a, .text, "{\"type\":\"ping\"}", mask);
    try testing.expectEqual(@as(u8, 0x81), frame[0]);
    try testing.expectEqual(@as(u8, 0x80 | 15), frame[1]);

    const h = (try parseHeader(frame)) orelse return error.TestExpectedHeader;
    try testing.expect(h.fin);
    try testing.expectEqual(Opcode.text, h.opcode);
    try testing.expect(h.masked);
    try testing.expectEqual(@as(u64, 15), h.len);
    try testing.expectEqual(@as(usize, 6), h.header_len);

    const payload = try a.dupe(u8, frame[h.header_len .. h.header_len + @as(usize, @intCast(h.len))]);
    applyMask(payload, h.mask);
    try testing.expectEqualStrings("{\"type\":\"ping\"}", payload);
}

test "payload length encodings: 125, 126 and 64 KiB" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const mask = [4]u8{ 1, 2, 3, 4 };

    for ([_]usize{ 0, 125, 126, 65535, 65536 }) |n| {
        const payload = try a.alloc(u8, n);
        @memset(payload, 'x');
        const frame = try encodeFrame(a, .binary, payload, mask);
        const h = (try parseHeader(frame)) orelse return error.TestExpectedHeader;
        try testing.expectEqual(@as(u64, n), h.len);
        try testing.expectEqual(n + h.header_len, frame.len);
    }
}

test "an incomplete header asks for more bytes" {
    const mask = [4]u8{ 0, 0, 0, 0 };
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const frame = try encodeFrame(a, .binary, "0123456789", mask);
    var i: usize = 0;
    while (i < 6) : (i += 1) {
        try testing.expect((try parseHeader(frame[0..i])) == null);
    }
    try testing.expect((try parseHeader(frame)) != null);
}

test "reserved bits and unknown opcodes are refused" {
    var bad = [_]u8{ 0x91, 0x00 };
    try testing.expectError(error.ReservedBits, parseHeader(&bad));
    bad[0] = 0x83; // opcode 3 does not exist
    try testing.expectError(error.BadFrame, parseHeader(&bad));
    // a 126-byte control frame is illegal
    const control = [_]u8{ 0x89, 126, 0x00, 0x7e };
    try testing.expectError(error.BadFrame, parseHeader(&control));
}

test "encoding a control frame over 125 bytes is refused" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const big = try a.alloc(u8, 126);
    @memset(big, 'x');
    try testing.expectError(error.ControlTooBig, encodeFrame(a, .ping, big, .{ 0, 0, 0, 0 }));
}

test "acceptKey matches the RFC 6455 example" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try acceptKey(a, "dGhlIHNhbXBsZSBub25jZQ==");
    try testing.expectEqualStrings("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", got);
}

test "handshake check accepts a correct 101 and refuses each fault" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const key = "dGhlIHNhbXBsZSBub25jZQ==";
    const accept = try acceptKey(a, key);

    const good = try std.fmt.allocPrint(a, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {s}\r\nSec-WebSocket-Protocol: opentunnel\r\n\r\n", .{accept});
    try checkHandshake(a, key, good);

    const wrong_status = try std.fmt.allocPrint(a, "HTTP/1.1 200 OK\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {s}\r\nSec-WebSocket-Protocol: opentunnel\r\n", .{accept});
    try testing.expectError(error.BadStatus, checkHandshake(a, key, wrong_status));

    const bad_accept = try std.fmt.allocPrint(a, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: nope\r\nSec-WebSocket-Protocol: opentunnel\r\n", .{});
    try testing.expectError(error.BadAccept, checkHandshake(a, key, bad_accept));

    const bad_upgrade = try std.fmt.allocPrint(a, "HTTP/1.1 101 Switching Protocols\r\nSec-WebSocket-Accept: {s}\r\nSec-WebSocket-Protocol: opentunnel\r\n", .{accept});
    try testing.expectError(error.BadUpgrade, checkHandshake(a, key, bad_upgrade));

    const bad_proto = try std.fmt.allocPrint(a, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {s}\r\nSec-WebSocket-Protocol: chat\r\n", .{accept});
    try testing.expectError(error.BadProtocol, checkHandshake(a, key, bad_proto));
}
