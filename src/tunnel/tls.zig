//! The local TLS terminator, over the vendored mbedTLS shim.
//!
//! OpenTunnel forwards raw TLS bytes: the hosted service never terminates
//! tenant TLS and holds no key. So the endpoint that your phone reaches is this
//! process, presenting the certificate from the tunnel identity and speaking
//! HTTP/1.1 to the daemon over loopback.
//!
//! Zig's standard library has a TLS client only, so the server side lives in
//! `third_party/mbedtls_shim/oi_tls.c`, a thin, socket-free surface that feeds
//! decrypted bytes in and out of fixed buffers. One `Server` per bridge
//! connection; the bridge loop owns the timing.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const c = @import("tls_c");

/// The state after one call. `want_read` means the peer owes us bytes,
/// `want_write` means we have ciphertext to send, `ok` means the call finished.
pub const State = enum {
    ok,
    want_read,
    want_write,
    closed,
    failed,

    fn from(raw: c_int) State {
        return switch (raw) {
            c.OI_TLS_OK => .ok,
            c.OI_TLS_WANT_READ => .want_read,
            c.OI_TLS_WANT_WRITE => .want_write,
            c.OI_TLS_CLOSED => .closed,
            else => .failed,
        };
    }
};

pub const InitError = error{ InitFailed, OutOfMemory };

pub const Server = struct {
    handle: *c.oi_tls,

    /// Parses the leaf plus chain and the PKCS#8 key. The PEM text must stay
    /// valid only for this call: mbedTLS copies what it needs.
    pub fn init(a: Allocator, cert_pem: []const u8, key_pem: []const u8) InitError!Server {
        var err: [192]u8 = @splat(0);
        const cert_z = dupeZ(a, cert_pem) catch return error.OutOfMemory;
        defer a.free(cert_z);
        const key_z = dupeZ(a, key_pem) catch return error.OutOfMemory;
        defer a.free(key_z);
        // mbedTLS wants PEM lengths that include the terminating NUL.
        const h = c.oi_tls_new(cert_z.ptr, cert_z.len + 1, key_z.ptr, key_z.len + 1, &err, err.len) orelse {
            if (std.mem.sliceTo(&err, 0).len > 0)
                std.debug.print("oi tunnel: TLS init: {s}\n", .{std.mem.sliceTo(&err, 0)});
            return error.InitFailed;
        };
        return .{ .handle = h };
    }

    pub fn deinit(self: *Server) void {
        c.oi_tls_free(self.handle);
        self.handle = undefined;
    }

    /// Ciphertext from the bridge. Returns how many bytes were accepted; the
    /// caller re-feeds the remainder after draining with `take`.
    pub fn feed(self: *Server, bytes: []const u8) usize {
        return c.oi_tls_feed(self.handle, bytes.ptr, bytes.len);
    }

    /// Ciphertext to send to the bridge.
    pub fn take(self: *Server, out: []u8) usize {
        return c.oi_tls_take(self.handle, out.ptr, out.len);
    }

    pub fn pendingOut(self: *Server) usize {
        return c.oi_tls_pending_out(self.handle);
    }

    pub fn handshake(self: *Server) State {
        return State.from(c.oi_tls_handshake(self.handle));
    }

    /// The state after a write, and how many input bytes it took. A partial
    /// write means the caller must resume at `consumed`, never from the start.
    pub const WriteResult = struct { state: State, consumed: usize };

    pub fn write(self: *Server, bytes: []const u8) WriteResult {
        var consumed: usize = 0;
        const raw = c.oi_tls_write(self.handle, bytes.ptr, bytes.len, &consumed);
        return .{ .state = State.from(raw), .consumed = consumed };
    }

    /// Decrypted application bytes, or a state when there are none yet.
    pub const ReadResult = union(enum) { data: usize, state: State };

    pub fn read(self: *Server, out: []u8) ReadResult {
        const raw = c.oi_tls_read(self.handle, out.ptr, out.len);
        if (raw > 0) return .{ .data = @intCast(raw) };
        if (raw == 0) return .{ .state = .want_read };
        if (raw == c.OI_TLS_WANT_WRITE) return .{ .state = .want_write };
        if (raw == c.OI_TLS_CLOSED) return .{ .state = .closed };
        return .{ .state = .failed };
    }

    pub fn lastError(self: *Server) []const u8 {
        return std.mem.span(c.oi_tls_error_text(self.handle));
    }
};

/// A NUL-terminated copy, which is what the C shim's string parameters want.
fn dupeZ(a: Allocator, s: []const u8) ![:0]u8 {
    const out = try a.allocSentinel(u8, s.len, 0);
    @memcpy(out, s);
    return out;
}

// ---- tests -------------------------------------------------------------------------

const testing = std.testing;


test "a malformed certificate is refused with a message" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectError(error.InitFailed, Server.init(a, "not a certificate", "not a key"));
}

