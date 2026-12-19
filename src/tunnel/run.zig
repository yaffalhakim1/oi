//! The running tunnel session: attach, then hand every opened bridge
//! connection to a local TLS terminator that pipes plaintext to the daemon.
//!
//! Threading, and why:
//!
//! - One reader job owns the WebSocket. It is the only writer of frames too,
//!   through `write_mu`, so two connections cannot interleave a frame.
//! - One job per bridge connection owns that connection's TLS engine and the
//!   local TCP socket. Only that job touches its `tls.Server`, which is not
//!   thread safe.
//! - One reader job per connection drains the local socket, so the connection
//!   job never blocks on a slow daemon while the visitor waits.
//!
//! A connection ends when the visitor half-closes (`end`), the service resets
//! it, or the local socket closes. The session ends when the WebSocket does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const net = std.Io.net;
const frames = @import("frames.zig");
const identity = @import("identity.zig");
const ws = @import("ws.zig");
const tls = @import("tls.zig");
const client = @import("client.zig");
const util = @import("../util.zig");

/// How many public connections one session accepts at once.
pub const max_connections = 64;

pub const Config = struct {
    /// Where the daemon listens, usually `127.0.0.1`.
    target_host: []const u8 = "127.0.0.1",
    target_port: u16 = 4173,
};

pub const Session = struct {
    a: Allocator,
    io: Io,
    cfg: Config,
    id: identity.Identity,
    /// The route claimed on the tunnel hostname ("" claims the apex).
    route: []const u8 = "",
    conn: *client.Connection,
    write_mu: Io.Mutex = .init,
    socks_mu: Io.Mutex = .init,
    socks: std.AutoHashMapUnmanaged(u32, *Sock) = .empty,
    closed: bool = false,
    /// Trace every frame to stderr. Set from OI_TUNNEL_DEBUG in serve.
    debug: bool = false,
    /// Set when the read loop ends, so the heartbeat exits before the caller
    /// frees this session.
    hb_stop: std.atomic.Value(bool) = .init(false),
    hb_done: std.atomic.Value(bool) = .init(true),
    /// Filled in by the session reader when `attached` arrives.
    attached: bool = false,
    /// Set true when the relay accepts the attach, so the daemon advertises
    /// its public URL only while the relay routes it.
    up: ?*std.atomic.Value(bool) = null,
    /// The service's session id from `attached`. Not a hostname.
    service_session: []const u8 = "",
    hostname: []const u8 = "",
    heartbeat_ms: i64 = 15000,
    idle_timeout_ms: i64 = 45000,
    /// Last time any frame arrived, for the idle deadline.
    rx_mu: Io.Mutex = .init,
    last_rx_ms: i64 = 0,

    pub fn hostnameOf(self: *Session) []const u8 {
        return if (self.hostname.len > 0) self.hostname else self.id.hostname;
    }

    /// Sends one binary frame under the writer lock.
    fn sendBinary(self: *Session, a: Allocator, conn_id: u32, payload: []const u8) !void {
        var scratch: [frames.conn_prefix + frames.max_payload]u8 = undefined;
        const frame = frames.writeData(&scratch, conn_id, payload) catch return error.TooBig;
        self.write_mu.lockUncancelable(self.io);
        defer self.write_mu.unlock(self.io);
        try self.conn.ws.sendBinary(a, frame);
    }

    fn sendText(self: *Session, a: Allocator, text: []const u8) !void {
        self.write_mu.lockUncancelable(self.io);
        defer self.write_mu.unlock(self.io);
        try self.conn.ws.sendText(a, text);
    }
};

/// One public connection: a TLS engine plus the local TCP stream.
const Sock = struct {
    session: *Session,
    /// Copied from the session: a reader that outlives it must not dereference
    /// the session to reach the io.
    io: Io,
    id: u32,
    name: []const u8,
    tls_srv: tls.Server,
    stream: net.Stream,

    mu: Io.Mutex = .init,
    cond: Io.Condition = .init,
    /// Ciphertext from the bridge, waiting for the TLS engine.
    in: std.ArrayList([]u8) = .empty,
    /// Plaintext from the local socket, waiting for the TLS engine.
    out: std.ArrayList([]u8) = .empty,
    in_closed: bool = false,
    out_closed: bool = false,
    dead: bool = false,
    /// The local reader has finished, so `cleanup` may free this Sock.
    local_done: std.atomic.Value(bool) = .init(false),

    fn pushIn(self: *Sock, a: Allocator, bytes: []const u8) void {
        self.mu.lockUncancelable(self.io);
        defer self.mu.unlock(self.io);
        if (self.dead) return;
        const copy = a.dupe(u8, bytes) catch return;
        self.in.append(a, copy) catch a.free(copy);
        self.cond.signal(self.io);
    }

    fn pushOut(self: *Sock, a: Allocator, bytes: []const u8) void {
        self.mu.lockUncancelable(self.io);
        defer self.mu.unlock(self.io);
        if (self.dead) return;
        const copy = a.dupe(u8, bytes) catch return;
        self.out.append(a, copy) catch a.free(copy);
        self.cond.signal(self.io);
    }

    fn stop(self: *Sock) void {
        self.mu.lockUncancelable(self.io);
        self.dead = true;
        self.cond.broadcast(self.io);
        self.mu.unlock(self.io);
    }

    /// Reads the local socket until it closes, queueing plaintext.
    fn readLocal(self: *Sock) void {
        const io = self.io;
        defer self.local_done.store(true, .release);
        const a = std.heap.page_allocator;
        while (true) {
            var dest: [16 * 1024]u8 = undefined;
            const n = readLocalChunk(io, &self.stream, &dest) catch break;
            self.pushOut(a, dest[0..n]);
        }
        self.mu.lockUncancelable(io);
        self.out_closed = true;
        self.cond.broadcast(io);
        self.mu.unlock(io);
    }

    /// The connection's worker: feed ciphertext, handshake, move bytes both
    /// ways. Only this job touches `tls_srv`.
    fn work(self: *Sock) void {
        const session = self.session;
        const io = session.io;
        const a = std.heap.page_allocator;
        defer self.cleanup();

        var out_buf: [16 * 1024]u8 = undefined;
        var app_buf: [16 * 1024]u8 = undefined;

        while (true) {
            session.socks_mu.lockUncancelable(io);
            const session_closed = session.closed;
            session.socks_mu.unlock(io);
            if (session_closed) return;

            self.mu.lockUncancelable(io);
            if (self.in.items.len == 0 and (self.out.items.len == 0 or self.out_closed)) {
                self.cond.waitTimeout(io, &self.mu, .{ .duration = .{ .raw = .fromMilliseconds(200), .clock = .awake } }) catch {};
            }
            var in_batch: std.ArrayList([]u8) = .empty;
            var out_batch: std.ArrayList([]u8) = .empty;
            std.mem.swap(std.ArrayList([]u8), &in_batch, &self.in);
            std.mem.swap(std.ArrayList([]u8), &out_batch, &self.out);
            const out_done = self.out_closed;
            const dead = self.dead;
            self.mu.unlock(io);
            defer {
                for (in_batch.items) |m| a.free(m);
                for (out_batch.items) |m| a.free(m);
                in_batch.deinit(a);
                out_batch.deinit(a);
            }
            if (dead) return;

            // Ciphertext in.
            for (in_batch.items) |chunk| {
                var off: usize = 0;
                while (off < chunk.len) {
                    const n = self.tls_srv.feed(chunk[off..]);
                    if (n == 0) break;
                    off += n;
                    self.pumpTls(a, &out_buf, &app_buf) catch {
                        _ = session.sendText(a, frames.resetJson(a, self.id, "upstream_io_error") catch "") catch {};
                        return;
                    };
                }
            }

            // Plaintext from the daemon, encrypted, then out.
            if (out_batch.items.len > 0) {
                var joined: std.ArrayList(u8) = .empty;
                defer joined.deinit(a);
                for (out_batch.items) |chunk| joined.appendSlice(a, chunk) catch return;
                var off: usize = 0;
                while (off < joined.items.len) {
                    const res = self.tls_srv.write(joined.items[off..]);
                    switch (res.state) {
                        .ok => off = joined.items.len,
                        .want_write => {
                            // mbedtls took `consumed` bytes and is blocked on its
                            // output buffer: drain, then resume after them.
                            // Restarting from `off` would encrypt the same
                            // plaintext twice and corrupt the response.
                            off += res.consumed;
                            self.drainOut(a, &out_buf) catch return;
                            if (res.consumed == 0 and self.tls_srv.pendingOut() == 0) {
                                _ = session.sendText(a, frames.resetJson(a, self.id, "upstream_io_error") catch "") catch {};
                                return;
                            }
                            continue;
                        },
                        else => {
                            _ = session.sendText(a, frames.resetJson(a, self.id, "upstream_io_error") catch "") catch {};
                            return;
                        },
                    }
                }
                self.drainOut(a, &out_buf) catch return;
            }
            if (out_done) {
                _ = session.sendText(a, endJson(a, self.id) catch return) catch return;
                return;
            }
        }
    }

    /// Runs the handshake or reads decrypted bytes and forwards them locally.
    fn pumpTls(self: *Sock, a: Allocator, out_buf: []u8, app_buf: []u8) !void {
        switch (self.tls_srv.handshake()) {
            .ok, .want_read => {},
            .want_write => return self.drainOut(a, out_buf),
            .failed => {
                std.debug.print("oi tunnel: TLS handshake failed: {s}\n", .{self.tls_srv.lastError()});
                return error.TlsFailed;
            },
            .closed => return error.Closed,
        }
        while (true) {
            switch (self.tls_srv.read(app_buf)) {
                .data => |n| {
                    var wbuf: [4096]u8 = undefined;
                    var sw = self.stream.writer(self.session.io, &wbuf);
                    try sw.interface.writeAll(app_buf[0..n]);
                    try sw.interface.flush();
                    try self.drainOut(a, out_buf);
                },
                .state => |s| switch (s) {
                    .want_read => return,
                    .want_write => return self.drainOut(a, out_buf),
                    .closed => return error.Closed,
                    else => return,
                },
            }
        }
    }

    /// Ciphertext produced by the engine goes to the bridge.
    fn drainOut(self: *Sock, a: Allocator, out_buf: []u8) !void {
        while (true) {
            const n = self.tls_srv.take(out_buf);
            if (n == 0) return;
            try self.session.sendBinary(a, self.id, out_buf[0..n]);
        }
    }

    fn cleanup(self: *Sock) void {
        const io = self.io;
        self.stop();
        self.stream.close(io);
        // The reader may still be inside a read that the close just woke. Give
        // it a moment; a reader that never returns keeps this Sock allocated
        // (it no longer touches the session, so the session may still be freed).
        var waited: u32 = 0;
        while (!self.local_done.load(.acquire) and waited < 100) : (waited += 1) {
            Io.sleep(io, .fromMilliseconds(10), .awake) catch break;
        }
        if (!self.local_done.load(.acquire)) {
            self.session.socks_mu.lockUncancelable(io);
            _ = self.session.socks.remove(self.id);
            self.session.socks_mu.unlock(io);
            return;
        }
        self.mu.lockUncancelable(io);
        for (self.in.items) |m| std.heap.page_allocator.free(m);
        for (self.out.items) |m| std.heap.page_allocator.free(m);
        self.in.deinit(std.heap.page_allocator);
        self.out.deinit(std.heap.page_allocator);
        self.mu.unlock(io);

        self.session.socks_mu.lockUncancelable(io);
        _ = self.session.socks.remove(self.id);
        self.session.socks_mu.unlock(io);
        self.tls_srv.deinit();
        std.heap.page_allocator.destroy(self);
    }
};

fn endJson(a: Allocator, conn: u32) ![]u8 {
    return frames.endJson(a, conn);
}

/// Opens the local socket and starts the two jobs for one bridge connection.
fn openSock(session: *Session, conn_id: u32, sni: []const u8) !void {
    const io = session.io;
    const a = std.heap.page_allocator;

    const sock = try a.create(Sock);
    errdefer a.destroy(sock);
    sock.* = .{
        .session = session,
        .io = io,
        .id = conn_id,
        .name = a.dupe(u8, sni) catch "",
        .tls_srv = undefined,
        .stream = undefined,
    };
    const bundle = session.id.pemBundle(a) catch return error.OutOfMemory;
    defer a.free(bundle);
    sock.tls_srv = tls.Server.init(a, bundle, session.id.private_key) catch |e| {
        std.debug.print("oi tunnel: TLS setup failed ({s})\n", .{@errorName(e)});
        return e;
    };

    const addr: net.IpAddress = net.IpAddress.parse(session.cfg.target_host, session.cfg.target_port) catch return error.BadTarget;
    sock.stream = addr.connect(io, .{ .mode = .stream }) catch |e| {
        std.debug.print("oi tunnel: cannot reach {s}:{d} ({s})\n", .{ session.cfg.target_host, session.cfg.target_port, @errorName(e) });
        return e;
    };

    session.socks_mu.lockUncancelable(io);
    session.socks.put(a, conn_id, sock) catch {
        session.socks_mu.unlock(io);
        return error.OutOfMemory;
    };
    session.socks_mu.unlock(io);

    _ = io.concurrent(Sock.readLocal, .{sock}) catch return error.SpawnFailed;
    _ = io.concurrent(Sock.work, .{sock}) catch return error.SpawnFailed;
}

/// Debug tracing of every frame, on when OI_TUNNEL_DEBUG is set. A production
/// tunnel that goes quiet is otherwise impossible to diagnose.
fn trace(on: bool, comptime fmt: []const u8, args: anytype) void {
    if (on) std.debug.print("oi tunnel: " ++ fmt ++ "\n", args);
}

/// Sends a JSON ping every `heartbeat_ms` so the service keeps the bridge
/// attached, and marks the session dead when nothing has arrived for
/// `idle_timeout_ms`. Without the ping the service retires a quiet bridge after
/// about a minute, which is what made the first working attach look flaky.
fn heartbeat(session: *Session) void {
    const io = session.io;
    const a = std.heap.page_allocator;
    // Sleep in short slices so teardown joins this job quickly.
    var elapsed: i64 = 0;
    defer session.hb_done.store(true, .release);
    while (true) {
        Io.sleep(io, .fromMilliseconds(250), .awake) catch return;
        if (session.hb_stop.load(.acquire)) return;
        session.socks_mu.lockUncancelable(io);
        const closed = session.closed;
        session.socks_mu.unlock(io);
        if (closed or session.conn.ws.closed) return;
        elapsed += 250;
        if (elapsed < @max(session.heartbeat_ms, 1000)) continue;
        elapsed = 0;

        const ping = frames.pingJson(a, @divTrunc(util.nowNs(io), std.time.ns_per_ms)) catch continue;
        defer a.free(ping);
        session.sendText(a, ping) catch return;

        session.rx_mu.lockUncancelable(io);
        const last = session.last_rx_ms;
        session.rx_mu.unlock(io);
        const idle = @divTrunc(util.nowNs(io), std.time.ns_per_ms) - last;
        if (last > 0 and idle > session.idle_timeout_ms) {
            std.debug.print("oi tunnel: no traffic for {d} ms, closing the session\n", .{idle});
            session.conn.ws.closed = true;
            session.conn.conn.stream_reader.stream.close(io);
            return;
        }
    }
}

fn markRx(session: *Session) void {
    session.rx_mu.lockUncancelable(session.io);
    session.last_rx_ms = @divTrunc(util.nowNs(session.io), std.time.ns_per_ms);
    session.rx_mu.unlock(session.io);
}

pub fn backoffMs(attempt: u32) u64 {
    var delay: u64 = 250;
    var i: u32 = 0;
    while (i < attempt and delay < 30000) : (i += 1) delay *= 2;
    return @min(delay, 30000);
}

/// True when no job still references the session, so the caller may free it.
/// A session that failed to unwind is leaked: a few hundred bytes per bridge
/// loss is cheaper than a use-after-free.
pub fn clean(session: *Session) bool {
    session.socks_mu.lockUncancelable(session.io);
    const none = session.socks.count() == 0;
    session.socks_mu.unlock(session.io);
    return none and session.hb_done.load(.acquire);
}

/// Runs one session until the WebSocket closes: attach, then serve frames.
pub fn run(session: *Session) void {
    const io = session.io;
    const a = std.heap.page_allocator;

    // attach: claim this process's route; the attach frame carries it.
    const routes = [_][]const u8{ if (session.route.len > 0) session.route else "@" };
    const attach = frames.attachJson(a, session.id.token, &routes, "oi", max_connections) catch return;
    defer a.free(attach);
    session.write_mu.lockUncancelable(io);
    const sent = session.conn.sendText(a, attach);
    session.write_mu.unlock(io);
    sent catch |e| {
        std.debug.print("oi tunnel: cannot send attach ({s})\n", .{@errorName(e)});
        return;
    };
    std.debug.print("oi tunnel: attach sent\n", .{});
    markRx(session);
    session.hb_done.store(false, .release);
    _ = io.concurrent(heartbeat, .{session}) catch {
        session.hb_done.store(true, .release);
    };
    while (true) {
        const msg = session.conn.ws.receive(a) catch |e| {
            trace(session.debug, "receive error {s}", .{@errorName(e)});
            std.debug.print("[dbg] receive error {s}\n", .{@errorName(e)});
            std.debug.print("oi tunnel: session ended ({s})\n", .{@errorName(e)});
            break;
        };
        markRx(session);
        trace(session.debug, "frame op={s} len={d} head={s}", .{ @tagName(msg.opcode), msg.payload.len, msg.payload[0..@min(msg.payload.len, 80)] });
        switch (msg.opcode) {
            .close => {
                a.free(msg.payload);
                break;
            },
            .ping => {
                // WebSocket-level ping: answer in kind.
                session.write_mu.lockUncancelable(io);
                session.conn.ws.send(a, .pong, msg.payload) catch {};
                session.write_mu.unlock(io);
                a.free(msg.payload);
            },
            .binary => {
                const d = frames.splitData(msg.payload) catch {
                    a.free(msg.payload);
                    continue;
                };
                session.socks_mu.lockUncancelable(io);
                const sock = session.socks.get(d.conn);
                session.socks_mu.unlock(io);
                if (sock) |s| s.pushIn(a, d.payload);
                a.free(msg.payload);
            },
            .text => {
                const c = frames.parseControl(a, msg.payload);
                a.free(msg.payload);
                if (c) |ctrl| {
                    if (std.mem.eql(u8, ctrl.type, "attached")) {
                        session.attached = true;
                        if (session.up) |p| p.store(true, .release);
                        session.service_session = a.dupe(u8, ctrl.session) catch "";
                        if (ctrl.heartbeat_ms > 0) session.heartbeat_ms = ctrl.heartbeat_ms;
                        if (ctrl.idle_timeout_ms > 0) session.idle_timeout_ms = ctrl.idle_timeout_ms;
                        std.debug.print("oi tunnel: attached ({s}), heartbeat {d} ms\n", .{ session.service_session, session.heartbeat_ms });
                    } else if (std.mem.eql(u8, ctrl.type, "attach_error")) {
                        std.debug.print("oi tunnel: attach refused: {s}\n", .{ctrl.text});
                        break;
                    } else if (std.mem.eql(u8, ctrl.type, "open")) {
                        const cid: u32 = @intCast(@max(0, ctrl.conn));
                        session.socks_mu.lockUncancelable(io);
                        const over = session.socks.count() >= max_connections;
                        session.socks_mu.unlock(io);
                        if (over) {
                            const rj = frames.resetJson(a, cid, "too_many_connections") catch "";
                            defer a.free(rj);
                            session.sendText(a, rj) catch {};
                        } else openSock(session, cid, ctrl.sni) catch {
                            const rj = frames.resetJson(a, cid, "upstream_connect_failed") catch "";
                            defer a.free(rj);
                            session.sendText(a, rj) catch {};
                        };
                    } else if (std.mem.eql(u8, ctrl.type, "end") or std.mem.eql(u8, ctrl.type, "reset")) {
                        const id: u32 = @intCast(@max(0, ctrl.conn));
                        session.socks_mu.lockUncancelable(io);
                        const sock = session.socks.get(id);
                        session.socks_mu.unlock(io);
                        if (sock) |s| {
                            s.mu.lockUncancelable(io);
                            s.in_closed = true;
                            s.dead = std.mem.eql(u8, ctrl.type, "reset");
                            s.cond.broadcast(io);
                            s.mu.unlock(io);
                        }
                    } else if (std.mem.eql(u8, ctrl.type, "ping")) {
                        const pong = frames.pongJson(a, ctrl.time_sent) catch continue;
                        defer a.free(pong);
                        session.sendText(a, pong) catch {};
                    }
                }
            },
            .cont, .pong => a.free(msg.payload),
        }
    }

    // Tear down every connection, then wait for the jobs that hold it: the
    // caller frees this session as soon as this returns.
    session.socks_mu.lockUncancelable(io);
    session.closed = true;
    var it = session.socks.valueIterator();
    while (it.next()) |sp| sp.*.stop();
    session.socks_mu.unlock(io);
    var waited: u32 = 0;
    while (waited < 200) : (waited += 1) {
        session.socks_mu.lockUncancelable(io);
        const n = session.socks.count();
        session.socks_mu.unlock(io);
        if (n == 0) break;
        Io.sleep(io, .fromMilliseconds(10), .awake) catch break;
    }
    session.hb_stop.store(true, .release);
    waited = 0;
    while (!session.hb_done.load(.acquire) and waited < 100) : (waited += 1) {
        Io.sleep(io, .fromMilliseconds(10), .awake) catch break;
    }
}

fn randMask(io: Io) [4]u8 {
    var m: [4]u8 = undefined;
    io.random(&m);
    return m;
}

/// Reads one available chunk from the local daemon.
///
/// `readSliceShort` fills the whole slice before it returns, so an SSE response
/// that stays open would sit in the tunnel until 16 KiB accumulated or the
/// daemon closed the socket. A single stream read forwards every net chunk as
/// soon as the daemon writes it.
fn readLocalChunk(io: Io, stream: *const net.Stream, dest: []u8) !usize {
    var bufs: [1][]u8 = .{dest};
    const n = try stream.read(io, &bufs);
    if (n == 0) return error.EndOfStream;
    return n;
}

test "local reader forwards a small chunk before the daemon closes" {
    const testing = std.testing;
    const io = testing.io;
    const addr: net.IpAddress = .{ .ip4 = net.Ip4Address.loopback(0) };
    var server = try addr.listen(io, .{ .reuse_address = true });
    defer server.deinit(io);
    const port = server.socket.address.getPort();

    const Server = struct {
        fn run(s_io: Io, srv: *net.Server) void {
            var stream = srv.accept(s_io) catch return;
            defer stream.close(s_io);
            var wbuf: [64]u8 = undefined;
            var w = stream.writer(s_io, &wbuf);
            w.interface.writeAll("data: ready\n\n") catch return;
            w.interface.flush() catch return;
            // Keep the socket open: an SSE response never reaches 16 KiB here.
            Io.sleep(s_io, .fromMilliseconds(1_000), .awake) catch {};
        }
    };
    var future = try io.concurrent(Server.run, .{ io, &server });
    defer future.cancel(io);

    const target: net.IpAddress = .{ .ip4 = net.Ip4Address.loopback(port) };
    const stream = try target.connect(io, .{ .mode = .stream });
    defer stream.close(io);

    var dest: [64]u8 = undefined;
    const started = util.monoMs(io);
    const n = try readLocalChunk(io, &stream, &dest);
    const elapsed = util.monoMs(io) - started;

    try testing.expectEqualStrings("data: ready\n\n", dest[0..n]);
    try testing.expect(elapsed < 500);
}
