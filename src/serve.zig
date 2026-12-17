//! `oi serve`: local HTTP daemon (OpenAPI 3.1 at /openapi.json, SSE at /events).
//!
//! Threading: one accept job, one job per connection. Read-only routes open
//! their own SQLite connection (WAL allows concurrent readers), so they
//! answer even while a turn runs. Mutating routes are executed on the main
//! thread, which owns the Kernel, through a command queue.
//!
//! Security: binds 127.0.0.1 unless `--host` says otherwise. The Host
//! header must be a loopback name to defeat DNS rebinding, and a browser
//! request from another site (its Origin) is refused, so web pages cannot
//! drive the daemon. On loopback no token is needed unless asked for
//! (`--token`, OI_SERVE_TOKEN); listening beyond loopback always needs one.
//! With a token, every route except /health needs `Authorization: Bearer
//! <token>` (or ?token=); it is printed and written to <data_dir>/serve.json
//! with 0600 perms.
//! Bound elsewhere (`--host`), IP-literal Hosts (which rebinding cannot
//! produce) and `--allow-host` names are accepted too.
//!
//! Web UI (`--web`): GET / and /s/{id} answer with the embedded single-page
//! app (web-next/, built into web-next/dist/index.html.gz). The page itself needs no
//! token; it reads one from the URL fragment printed at start and sends it
//! like any other client. It may not be framed (clickjacking approvals).

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const net = std.Io.net;
const http = std.http;
const json = @import("json.zig");
const util = @import("util.zig");
const agent = @import("agent.zig");
const checkpoint = @import("checkpoint.zig");
const rewind = @import("rewind.zig");
const commands = @import("commands.zig");
const config = @import("config.zig");
const rules = @import("rules.zig");
const Store = @import("Store.zig");
const inbox = @import("inbox.zig");
const vcs = @import("api/vcs.zig");
const Kernel = @import("Kernel.zig");
const subagent = @import("subagent.zig");
const build_options = @import("build_options");
const version = build_options.version;

/// The web UI: gzipped HTML from `bun run build:web`, or a plain page that
/// explains how to build it.
const web_page = @embedFile("web_ui");

pub const Options = struct {
    /// 4173, not OpenCode's 4096: the two daemons must be able to run side by
    /// side, and 4173 is the address existing bookmarks already use.
    port: u16 = 4173,
    /// The address to listen on ("" = 127.0.0.1). Anything but loopback
    /// makes the daemon reachable from other machines.
    host: []const u8 = "",
    /// Host header names accepted besides loopback and IP literals when
    /// listening beyond loopback (a LAN or Tailscale name).
    allow_hosts: []const []const u8 = &.{},
    /// Require a bearer token on loopback too (`--token`). Always on with
    /// `host` beyond loopback or OI_SERVE_TOKEN set.
    require_token: bool = false,
    /// Also serve the web UI.
    web: bool = false,
    /// Attach the OpenTunnel bridge and publish the public URL.
    tunnel: bool = false,
    /// GET /models: the models a client may pick from, as JSON
    /// ({current, effort, fast, models: [{id, name, provider, provider_name, connected, efforts, fast}]}); runs on the
    /// main thread. Null lists every model in the catalog.
    models: ?*const fn (k: *Kernel, a: Allocator) Allocator.Error![]const u8 = null,
};

const Server = struct {
    k: *Kernel,
    io: Io,
    gpa: Allocator,
    token: []const u8,
    /// The API secret: the password for HTTP Basic on /v1 and for pairing.
    /// Persisted beside the store, so tokens and pair links survive a restart.
    secret: []const u8 = "",
    port: u16,
    opts: Options,

    pair_mu: Io.Mutex = .init,
    pairs: @import("api/auth.zig").PairCodes = .{},
    /// Paired devices, for listing and revocation. Loaded in `run`.
    devices: @import("api/tokens.zig").Store = undefined,
    /// The public URL while a tunnel session is attached, "" otherwise.
    tunnel_mu: Io.Mutex = .init,
    tunnel_url: []const u8 = "",
    tunnel_host: []const u8 = "",
    /// True once the bridge is attached, and the relay routes the public URL.
    /// The URL is advertised only then: printing it earlier hands out a link
    /// the relay does not serve yet.
    tunnel_up: std.atomic.Value(bool) = .init(false),

    shell_mu: Io.Mutex = .init,
    shells: std.StringArrayHashMapUnmanaged(ShellJob) = .empty,

    /// Prompts waiting for the running turn, per session, oldest first.

    cmd_mu: Io.Mutex = .init,
    cmd_cond: Io.Condition = .init,
    cmds: std.ArrayList(*Cmd) = .empty,

    perm_mu: Io.Mutex = .init,
    /// Open approval requests by permission id ("p<n>").
    perms: std.StringArrayHashMapUnmanaged(Pending) = .empty,

    question_mu: Io.Mutex = .init,
    /// Open `question` calls by question id ("q<n>"), so a client that
    /// connects late still sees what is waiting.
    questions: std.StringArrayHashMapUnmanaged(Pending) = .empty,

    conns: Io.Group = .init,
    /// Listening beyond loopback (`--host`).
    exposed: bool = false,

    busy_mu: Io.Mutex = .init,
    /// Root sessions with a turn running (GET /session reports them).
    busy: std.StringHashMapUnmanaged(void) = .empty,

    drain_mu: Io.Mutex = .init,
    /// Sessions whose next inbox prompt should start after the current pump.
    /// A kernel sink may not start a turn itself: starting one can emit again.
    drains: std.ArrayList(Drain) = .empty,

    /// Kernel sink (main thread): follows turns starting and ending.
    fn track(srv: *Server, u: Kernel.Update) void {
        if (u.parent_session_id.len > 0) return;
        if (u.kind != .turn_start and u.kind != .turn_end) return;
        srv.busy_mu.lockUncancelable(srv.io);
        defer srv.busy_mu.unlock(srv.io);
        if (u.kind == .turn_start) {
            if (srv.busy.contains(u.session_id)) return;
            const key = srv.gpa.dupe(u8, u.session_id) catch return;
            srv.busy.put(srv.gpa, key, {}) catch srv.gpa.free(key);
        } else if (srv.busy.fetchRemove(u.session_id)) |kv| {
            srv.gpa.free(kv.key);
            // a stop resumes only steers; a normal end takes the next prompt
            srv.queueDrain(u.session_id, std.mem.eql(u8, u.text, "cancelled"));
        }
    }

    fn queueDrain(srv: *Server, sid: []const u8, steers_only: bool) void {
        const key = srv.gpa.dupe(u8, sid) catch return;
        srv.drain_mu.lockUncancelable(srv.io);
        defer srv.drain_mu.unlock(srv.io);
        srv.drains.append(srv.gpa, .{ .sid = key, .steers_only = steers_only }) catch srv.gpa.free(key);
    }

    /// Starts queued work after a kernel pump, never from inside a sink.
    fn runDrains(srv: *Server) void {
        var batch: std.ArrayList(Drain) = .empty;
        defer batch.deinit(srv.gpa);
        srv.drain_mu.lockUncancelable(srv.io);
        std.mem.swap(std.ArrayList(Drain), &batch, &srv.drains);
        srv.drain_mu.unlock(srv.io);
        for (batch.items) |d| {
            srv.drainInbox(d.sid, d.steers_only);
            srv.gpa.free(d.sid);
        }
    }

    /// Tells clients that a session's inbox changed (`op`: added, changed,
    /// cancelled, delivered). The payload is a small JSON op the web app reads.
    fn notifyInbox(srv: *Server, sid: []const u8, op: []const u8) void {
        srv.k.emit(.{ .kind = .inbox, .session_id = sid, .root_session_id = sid, .raw = op });
    }

    /// Starts the next pending prompt for a session. Runs on the main thread,
    /// from the kernel sink when a turn ends. `steers_only` keeps the queue
    /// parked after a user stop.
    fn drainInbox(srv: *Server, sid: []const u8, steers_only: bool) void {
        var arena: std.heap.ArenaAllocator = .init(srv.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const taken = (if (steers_only) inbox.takeSteer(srv.k.store.db, a, sid) else inbox.takeNext(srv.k.store.db, a, sid)) catch null;
        const row = taken orelse return;
        var cmd: Cmd = .{ .kind = .prompt, .sid = sid, .arg = row.body };
        _ = exec(srv, a, &cmd) catch {};
        if (cmd.result.len > 0) srv.gpa.free(cmd.result);
        if (cmd.status != 202 and cmd.status != 200) return;
        srv.notifyInbox(sid, "{\"op\":\"delivered\"}");
    }

    /// Starts pending inbox work left from before a daemon restart: one turn
    /// per idle session; later rows follow at each turn end.
    fn wakeInbox(srv: *Server) void {
        var arena: std.heap.ArenaAllocator = .init(srv.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var sids: std.ArrayList([]const u8) = .empty;
        var st = srv.k.store.db.prepare("SELECT DISTINCT session_id FROM inbox", .{}) catch return;
        defer st.deinit();
        while (st.step() catch false) {
            const sid = a.dupe(u8, st.text(0)) catch return;
            sids.append(a, sid) catch return;
        }
        for (sids.items) |sid| srv.drainInbox(sid, false);
    }

    fn tunnelHost(srv: *Server) []const u8 {
        srv.tunnel_mu.lockUncancelable(srv.io);
        defer srv.tunnel_mu.unlock(srv.io);
        return srv.tunnel_host;
    }

    fn isBusy(srv: *Server, sid: []const u8) bool {
        srv.busy_mu.lockUncancelable(srv.io);
        defer srv.busy_mu.unlock(srv.io);
        return srv.busy.contains(sid);
    }
};

const Drain = struct {
    sid: []const u8,
    steers_only: bool,
};

/// A shell job the API knows about: enough to page its output and kill it.
const ShellJob = struct {
    pid: u32,
    out_path: []const u8,
    command: []const u8,
};

/// An approval request waiting for a client.
const Pending = struct {
    /// The kernel's ask id.
    ask: u32,
    /// Its `permission` notice as /events sends it (data JSON), for
    /// GET /permission: a client that connects later still sees it.
    update: []u8,
};

/// A kernel operation queued for the main thread. The connection job that
/// submitted it waits on `done`; `result` is owned by gpa.
const Cmd = struct {
    kind: Kind,
    sid: []const u8 = "",
    arg: []const u8 = "",
    status: u16 = 200,
    /// A steer: the reply is 200 on every route, since neither a turn started
    /// nor a prompt was queued.
    steered: bool = false,
    result: []u8 = &.{},
    done: Io.Event = .unset,

    const Kind = enum { new, prompt, inbox_patch, rewind, @"export", import, cancel, children, commands, models, jobs, add_project, remove_project, rename_session, delete_session, fork_session, move_session, agents, skills, compact, rules, rule_add, rule_remove };
};

/// A turn started by POST /session/{id}/prompt.
const Running = struct {
    srv: *Server,
    /// Set when the client waits for the result ("wait": true).
    cmd: ?*Cmd,
    sid: []const u8,
    model: []const u8,
    turn: ?*@import("Turn.zig") = null,

    fn done(r: *Running, k: *Kernel, _: Kernel.Result) void {
        const t = r.turn.?;
        const res = t.result;
        if (r.cmd) |cmd| {
            const gpa = r.srv.gpa;
            const err_json = if (res.err.len == 0) gpa.dupe(u8, "null") catch "" else json.quote(gpa, res.err) catch "\"error\"";
            defer gpa.free(err_json);
            cmd.result = std.fmt.allocPrint(gpa, "{{\"session_id\":{f},\"model\":{f},\"stop_reason\":{f},\"steps\":{d},\"tokens_in\":{d},\"tokens_out\":{d},\"cost_usd\":{d},\"error\":{s}}}", .{
                json.fmtString(r.sid), json.fmtString(r.model), json.fmtString(res.stop_reason), res.steps, res.tokens_in, res.tokens_out, res.cost_usd, err_json,
            }) catch &.{};
            cmd.done.set(k.io);
        }
        t.destroy();
        r.srv.gpa.free(r.sid);
        r.srv.gpa.free(r.model);
        r.srv.gpa.destroy(r);
    }
};

/// Runs the daemon until the process is killed.
pub fn run(k: *Kernel, opts: Options) u8 {
    const io = k.io;
    const gpa = k.gpa;
    const a = k.arena.allocator();
    const port = opts.port;
    var srv: Server = .{ .k = k, .io = io, .gpa = gpa, .token = "", .port = port, .opts = opts };

    var tok: [16]u8 = undefined;
    io.random(&tok);
    srv.token = a.dupe(u8, &std.fmt.bytesToHex(tok, .lower)) catch return 1;
    const env_tok = util.getenv(k.env, "OI_SERVE_TOKEN");
    const want_token = opts.require_token or env_tok.len > 0;

    srv.secret = loadOrCreateSecret(k, a) catch |e| {
        std.debug.print("oi serve: cannot load the API secret: {s}\n", .{@errorName(e)});
        return 1;
    };
    srv.devices = @import("api/tokens.zig").Store.init(a, io, k.cfg.data_dir);
    srv.devices.load();
    srv.pairs = .init(gpa);
    // One secret for both surfaces: the legacy Bearer token the web UI stores,
    // and the Basic password for /v1. It is stable across restarts, so a
    // bookmark and a paired device keep working.
    srv.token = srv.secret;
    // An explicit OI_SERVE_TOKEN still wins, as before.
    if (env_tok.len > 0) srv.token = env_tok;

    const addr: net.IpAddress = if (opts.host.len == 0) .{ .ip4 = .loopback(port) } else net.IpAddress.parse(opts.host, port) catch {
        std.debug.print("oi serve: --host needs an IP address (such as 0.0.0.0 or 100.64.0.1), not \"{s}\"\n", .{opts.host});
        return 1;
    };
    var listener = addr.listen(io, .{ .reuse_address = true }) catch |e| {
        std.debug.print("oi serve: cannot listen on {s}:{d}: {s}\n", .{ if (opts.host.len > 0) opts.host else "127.0.0.1", port, @errorName(e) });
        return 1;
    };
    defer listener.deinit(io);
    srv.port = listener.socket.address.getPort();
    // `--host` names one interface, which is not loopback: serve loopback too so
    // the bookmark on this machine keeps working while the network link is up,
    // and so `oi pair` can print a local link and a public link side by side.
    const wildcard = std.mem.eql(u8, opts.host, "0.0.0.0") or std.mem.eql(u8, opts.host, "::");
    var loop_listener: ?net.Server = null;
    defer if (loop_listener) |*l| l.deinit(io);
    if (opts.host.len > 0 and !wildcard and !isLoopbackHost(opts.host)) {
        const loop: net.IpAddress = .{ .ip4 = .loopback(srv.port) };
        loop_listener = loop.listen(io, .{ .reuse_address = true }) catch |e| blk: {
            std.debug.print("oi serve: cannot also listen on 127.0.0.1:{d}: {s}\n", .{ srv.port, @errorName(e) });
            break :blk null;
        };
    }
    const exposed = opts.host.len > 0 and !isLoopbackHost(opts.host) and !std.mem.eql(u8, opts.host, "::1");
    srv.exposed = exposed;
    // beyond loopback the network can reach it: a token, always
    // The secret stays the Bearer token even on loopback: the web UI and a
    // paired device send it, and blanking it would lock them out.
    _ = want_token;
    // where this machine's own clients connect
    const any = std.mem.eql(u8, opts.host, "0.0.0.0") or std.mem.eql(u8, opts.host, "::");
    const local = if (!exposed or any) "127.0.0.1" else if (std.mem.findScalar(u8, opts.host, ':') != null) (std.fmt.allocPrint(a, "[{s}]", .{opts.host}) catch return 1) else opts.host;

    const info_path = util.join(a, &.{ k.cfg.data_dir, "serve.json" }) catch return 1;
    const info = std.fmt.allocPrint(a, "{{\"url\":\"http://{s}:{d}\",\"token\":{f},\"pid\":{d},\"port\":{d},\"web\":{},\"tunnel\":{}}}", .{ local, srv.port, json.fmtString(srv.token), pid(), srv.port, opts.web, opts.tunnel }) catch return 1;
    writePrivate(io, k.cfg.data_dir, info_path, info) catch |e| {
        std.debug.print("oi serve: cannot write {s}: {s}\n", .{ info_path, @errorName(e) });
    };
    {
        var buf: [1024]u8 = undefined;
        var w = Io.File.stdout().writer(io, &buf);
        if (srv.token.len > 0) {
            w.interface.print("oi serve: http://{s}:{d}  (token {s}, also in {s})\n", .{ local, srv.port, srv.token, info_path }) catch {};
        } else {
            w.interface.print("oi serve: http://{s}:{d}\n", .{ local, srv.port }) catch {};
        }
        w.interface.writeAll("  OpenAPI: GET /openapi.json · stream: GET /events · prompt: POST /session/{id}/prompt\n") catch {};
        w.interface.print("  API:     http://{s}:{d}/v1  (Basic user \"oi\", password in {s}/secret)\n", .{ local, srv.port, k.cfg.data_dir }) catch {};
        // the fragment never reaches a server or a Referer header
        if (opts.web) {
            if (srv.token.len > 0) {
                w.interface.print("  web UI: http://{s}:{d}/#token={s}\n", .{ local, srv.port, srv.token }) catch {};
            } else {
                w.interface.print("  web UI: http://{s}:{d}/\n", .{ local, srv.port }) catch {};
            }
        }
        if (srv.token.len == 0) {
            w.interface.writeAll("  warning: no token. Any program or user on this machine can use this port to run commands as you\n" ++
                "  (other websites cannot: their requests are refused). Start with --token to require one.\n") catch {};
        }
        if (exposed) {
            // like vite --host: every address other devices can use
            const path = if (opts.web) "/" else "";
            if (any) {
                const addrs = networkAddrs(a);
                for (addrs) |na| {
                    w.interface.print("  {s} http://{s}:{d}{s}{s}{s}\n", .{
                        if (na.tailscale) "Tailscale:" else "Network:  ", na.ip, srv.port, path, if (opts.web) "#token=" else "", if (opts.web) srv.token else "",
                    }) catch {};
                }
                if (addrs.len == 0) w.interface.print("  Network:   http://<this machine's address>:{d}{s}\n", .{ srv.port, path }) catch {};
            } else {
                w.interface.print("  Network:   http://{s}:{d}{s}{s}{s}\n", .{ local, srv.port, path, if (opts.web) "#token=" else "", if (opts.web) srv.token else "" }) catch {};
            }
            w.interface.print("  warning: listening on {s}: anyone who can reach this port and has the token can run commands here,\n" ++
                "  and plain HTTP shows the token to the network. Prefer a private network (Tailscale, a VPN) or a TLS proxy.\n", .{opts.host}) catch {};
        }
        w.interface.flush() catch {};
    }

    k.asker = .init(&srv, ask, dismiss);
    k.questioner = .init(&srv, askQuestion, dismissQuestion);
    const tracker = k.subscribe(.init(&srv, Server.track));
    defer k.unsubscribe(tracker);
    srv.wakeInbox();
    defer k.asker = null;
    defer k.questioner = null;
    k.refreshCatalogInBackground();
    if (opts.tunnel) startTunnel(&srv, a);
    var acceptor = io.concurrent(acceptLoop, .{ &srv, &listener }) catch {
        std.debug.print("oi serve: cannot start the accept loop\n", .{});
        return 1;
    };
    var loop_acceptor: ?@TypeOf(acceptor) = null;
    if (loop_listener) |*ll| {
        loop_acceptor = io.concurrent(acceptLoop, .{ &srv, ll }) catch null;
    }
    defer {
        acceptor.cancel(io);
        if (loop_acceptor) |*fut| fut.cancel(io);
        srv.conns.cancel(io);
    }

    // Main thread: execute kernel commands in order, and pump the kernel
    // in between so turns on any number of sessions advance together.
    var batch: std.ArrayList(*Cmd) = .empty;
    defer batch.deinit(gpa);
    while (true) {
        srv.cmd_mu.lockUncancelable(io);
        std.mem.swap(std.ArrayList(*Cmd), &batch, &srv.cmds);
        srv.cmd_mu.unlock(io);
        for (batch.items) |cmd| {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const deferred = exec(&srv, arena.allocator(), cmd) catch blk: {
                cmd.status = 500;
                cmd.result = gpa.dupe(u8, "{\"error\":\"out of memory\"}") catch &.{};
                break :blk false;
            };
            // a waited-for prompt answers when its turn ends
            if (!deferred) cmd.done.set(io);
        }
        batch.clearRetainingCapacity();
        k.pumpSmart(50);
        srv.runDrains();
    }
}

const pid = @import("platform.zig").pid;

/// Writes `data` to `path`, readable by the owner only.
fn writePrivate(io: Io, dir: []const u8, path: []const u8, data: []const u8) !void {
    const cwd = Io.Dir.cwd();
    cwd.createDirPath(io, dir) catch {};
    const perms: Io.File.Permissions = if (builtin.os.tag == .windows) .default_file else .fromMode(0o600);
    var f = try cwd.createFile(io, path, .{ .permissions = perms });
    defer f.close(io);
    // an existing file keeps its mode on open; tighten it
    if (builtin.os.tag != .windows) f.setPermissions(io, perms) catch {};
    try f.writeStreamingAll(io, data);
}

/// The `/v1` secret in `<data>/secret`, created on first run (0600 on POSIX).
/// It is the Basic password for the API and the key that signs session tokens,
/// so it must survive restarts: a fresh random value each boot would revoke
/// every paired device.
fn loadOrCreateSecret(k: *Kernel, a: Allocator) ![]const u8 {
    const path = try util.join(a, &.{ k.cfg.data_dir, "secret" });
    const cwd = Io.Dir.cwd();
    if (cwd.openFile(k.io, path, .{})) |f| {
        defer f.close(k.io);
        var buf: [128]u8 = @splat(0);
        const n = f.readPositionalAll(k.io, &buf, 0) catch 0;
        const text = std.mem.trim(u8, buf[0..n], " \t\r\n\x00");
        if (text.len >= 16) return try a.dupe(u8, text);
    } else |_| {}
    var raw: [32]u8 = undefined;
    k.io.random(&raw);
    const out = try std.fmt.allocPrint(a, "{s}", .{std.fmt.bytesToHex(raw, .lower)});
    try writePrivate(k.io, k.cfg.data_dir, path, out);
    return out;
}

const TunnelCtx = struct {
    srv: *Server,
    id: @import("tunnel/tunnel.zig").identity.Identity,
    /// The subdomain this process claims; see `identity.routeForToken`.
    route: []const u8,
};

/// Publishes the public URL and runs the bridge in a background job. The
/// identity is read here, so a missing one is reported at startup instead of
/// inside the job.
fn startTunnel(srv: *Server, a: Allocator) void {
    const t = @import("tunnel/tunnel.zig");
    const dir = util.join(a, &.{ srv.k.cfg.data_dir, "tunnel" }) catch return;
    const id = t.identity.load(a, srv.io, dir) catch |e| {
        std.debug.print("oi tunnel: no usable identity in {s} ({s}); pair links stay local\n", .{ dir, @errorName(e) });
        return;
    };
    // Claim a random route on the tunnel hostname rather than the hostname
    // itself: certificate transparency logs list tunnel hostnames, so the apex
    // is easy to find, while the route is not.
    const claimed = t.identity.routeForToken(a, id.token) catch return;
    const host = std.fmt.allocPrint(a, "{s}.{s}", .{ claimed, id.hostname }) catch return;
    const url = std.fmt.allocPrint(a, "https://{s}", .{host}) catch return;
    srv.tunnel_mu.lockUncancelable(srv.io);
    srv.tunnel_url = url;
    srv.tunnel_host = host;
    srv.tunnel_mu.unlock(srv.io);
    std.debug.print("oi tunnel: public URL {s}\n", .{url});

    // The bridge forwards the public hostname in `Host`, so the allowlist must
    // accept it or every request through the URL is refused as a rebinding
    // attempt. Extend the list rather than replacing it.
    const old = srv.opts.allow_hosts;
    const extra = a.alloc([]const u8, old.len + 1) catch return;
    @memcpy(extra[0..old.len], old);
    extra[old.len] = host;
    srv.opts.allow_hosts = extra;

    const ctx = a.create(TunnelCtx) catch return;
    ctx.* = .{ .srv = srv, .id = id, .route = claimed };
    _ = srv.io.concurrent(tunnelJob, .{ctx}) catch {
        std.debug.print("oi tunnel: cannot start the bridge job\n", .{});
    };
}

fn tunnelJob(ctx: *TunnelCtx) void {
    const t = @import("tunnel/tunnel.zig");
    const srv = ctx.srv;
    const a = std.heap.page_allocator;
    const io = srv.io;
    var attempt: u32 = 0;
    // Reconnect for the life of the daemon: the public URL must come back on
    // its own after a network drop, a sleep, or a service restart.
    while (true) {
        std.debug.print("oi tunnel: connecting to {s} as {s}\n", .{ client_host, ctx.id.hostname });
        const conn = t.client.open(a, io, client_host, ctx.id.id) catch |e| {
            std.debug.print("oi tunnel: connect failed ({s}), retrying\n", .{@errorName(e)});
            attempt += 1;
            std.Io.sleep(io, .fromMilliseconds(@intCast(t.run.backoffMs(attempt))), .awake) catch return;
            continue;
        };
        const session = a.create(t.run.Session) catch return;
        srv.tunnel_up.store(false, .release);
        session.* = .{
            .a = a,
            .io = io,
            .cfg = .{ .target_port = srv.port },
            .id = ctx.id,
            .route = ctx.route,
            .conn = conn,
            .up = &srv.tunnel_up,
            .debug = util.getenv(srv.k.env, "OI_TUNNEL_DEBUG").len > 0,
        };
        t.run.run(session);
        const attached = session.attached;
        srv.tunnel_up.store(false, .release);
        // Free it only when every job that touched it has stopped.
        if (t.run.clean(session)) a.destroy(session);
        conn.close();
        attempt = if (attached) 1 else attempt + 1;
        std.Io.sleep(io, .fromMilliseconds(@intCast(t.run.backoffMs(attempt))), .awake) catch return;
    }
}

/// The hosted service host, without a scheme.
const client_host = "opentunnel.xyz";

/// A model's knobs for clients: the effort levels it accepts (empty: it/// does not reason; null: any level) and whether it has fast mode.
pub fn modelCaps(b: *std.ArrayList(u8), a: Allocator, m: @import("catalog.zig").Model) Allocator.Error!void {
    if (!m.reasoning) {
        try b.appendSlice(a, "\"efforts\":[]");
    } else if (m.efforts.len == 0) {
        try b.appendSlice(a, "\"efforts\":null");
    } else {
        try b.appendSlice(a, "\"efforts\":[");
        for (m.efforts, 0..) |e, i| try b.print(a, "{s}{f}", .{ if (i > 0) "," else "", json.fmtString(e) });
        try b.append(a, ']');
    }
    try b.print(a, ",\"fast\":{}", .{m.fastMode() != .none});
}

/// A validated prompt body: what the turn needs once the kind of delivery is
/// known. Invalid input answers the client directly and returns null.
const PromptSpec = struct {
    text: []const u8,
    wait: bool,
    agent_profile: ?*const subagent.Profile,
    model: @import("catalog.zig").Model,
    effort: []const u8,
    fast: ?bool,
    prompt_blocks: json.Value,
};

fn parsePromptSpec(srv: *Server, a: Allocator, k: *Kernel, cmd: *Cmd, sid: []const u8, v: json.Value) Allocator.Error!?PromptSpec {
    const gpa = srv.gpa;
    var agent_profile: ?*const subagent.Profile = null;
    const agent_name = json.str(v, "agent");
    if (agent_name.len > 0) {
        agent_profile = k.agents.find(agent_name) orelse {
            cmd.status = 400;
            cmd.result = try std.fmt.allocPrint(gpa, "{{\"error\":{f}}}", .{
                json.fmtString(try std.fmt.allocPrint(a, "unknown agent \"{s}\"", .{agent_name})),
            });
            return null;
        };
    }
    // explicit model, else the model this session last used, else the default
    var model_ref = json.str(v, "model");
    if (model_ref.len == 0) model_ref = k.sessionLastModel(a, sid);
    var model = k.model;
    if (model_ref.len > 0) {
        if (k.catalog.resolve(model_ref)) |m| {
            model = m;
        } else if (json.str(v, "model").len > 0) {
            cmd.status = 400;
            cmd.result = try std.fmt.allocPrint(gpa, "{{\"error\":{f}}}", .{
                json.fmtString(try std.fmt.allocPrint(a, "unknown model \"{s}\"", .{model_ref})),
            });
            return null;
        }
    }
    var why: []const u8 = "";
    var blocks = json.emptyArray(a);
    const img_blocks = agent.imageBlocks(a, json.arr(v, "images"), &why) catch |e| {
        cmd.status = 400;
        cmd.result = try std.fmt.allocPrint(gpa, "{{\"error\":{f}}}", .{json.fmtString(if (e == error.Invalid) why else "out of memory")});
        return null;
    };
    for (json.items(img_blocks)) |b| try json.push(&blocks, b);
    const file_blocks = agent.fileBlocks(k, a, json.arr(v, "files"), &why) catch |e| {
        cmd.status = 400;
        cmd.result = try std.fmt.allocPrint(gpa, "{{\"error\":{f}}}", .{json.fmtString(if (e == error.Invalid) why else "out of memory")});
        return null;
    };
    for (json.items(file_blocks)) |b| try json.push(&blocks, b);
    const prompt_blocks: json.Value = if (json.items(blocks).len > 0) blocks else .null;
    const effort = json.str(v, "effort");
    if (effort.len > 0) for (config.effort_levels) |l| {
        if (std.mem.eql(u8, l, effort)) break;
    } else {
        cmd.status = 400;
        cmd.result = try gpa.dupe(u8, "{\"error\":\"effort must be none, minimal, low, medium, high, xhigh or max\"}");
        return null;
    };
    const fast: ?bool = if (json.get(v, "fast")) |f| (if (f == .bool) f.bool else null) else null;
    return .{
        .text = json.str(v, "text"),
        .wait = json.boolean(v, "wait"),
        .agent_profile = agent_profile,
        .model = model,
        .effort = effort,
        .fast = fast,
        .prompt_blocks = prompt_blocks,
    };
}

/// Starts a turn for a validated prompt, answering 202 (or holding the reply
/// until turn end when the client asked to wait).
fn startPromptCmd(srv: *Server, a: Allocator, k: *Kernel, cmd: *Cmd, sid: []const u8, spec: PromptSpec, steer: bool) Allocator.Error!bool {
    _ = a;
    const gpa = srv.gpa;
    const run_state = try gpa.create(Running);
    run_state.* = .{ .srv = srv, .cmd = if (spec.wait) cmd else null, .sid = try gpa.dupe(u8, sid), .model = try spec.model.ref(gpa) };
    run_state.turn = agent.startPrompt(k, .{
        .sid = sid,
        .text = spec.text,
        .model = spec.model,
        .effort = if (spec.effort.len > 0) spec.effort else null,
        .fast = spec.fast,
        .blocks = spec.prompt_blocks,
        .agent = spec.agent_profile,
    }, .init(run_state, Running.done)) catch |e| {
        gpa.free(run_state.sid);
        gpa.free(run_state.model);
        gpa.destroy(run_state);
        cmd.status = if (e == error.Busy) 409 else 500;
        cmd.result = try gpa.dupe(u8, switch (e) {
            error.Busy => "{\"error\":\"a turn is already running on this session\"}",
            error.OutOfMemory => "{\"error\":\"out of memory\"}",
            error.Store => "{\"error\":\"store error\"}",
        });
        return false;
    };
    if (spec.wait) return true;
    cmd.status = 202;
    cmd.result = if (steer)
        try std.fmt.allocPrint(gpa, "{{\"session_id\":{f},\"model\":{f},\"status\":\"running\",\"steered\":false}}", .{ json.fmtString(sid), json.fmtString(run_state.model) })
    else
        try std.fmt.allocPrint(gpa, "{{\"session_id\":{f},\"model\":{f},\"status\":\"running\"}}", .{ json.fmtString(sid), json.fmtString(run_state.model) });
    return false;
}

/// A prompt command. A busy session keeps the text in the inbox: as a pending
/// steer when asked, else in the queue. The turn promotes steers at its next
/// step boundary; the queue runs one prompt at each turn end.
fn execPrompt(srv: *Server, a: Allocator, k: *Kernel, cmd: *Cmd) Allocator.Error!bool {
    const gpa = srv.gpa;
    const info = (k.store.getSession(a, cmd.sid) catch null) orelse {
        cmd.status = 404;
        cmd.result = try gpa.dupe(u8, "{\"error\":\"no such session\"}");
        return false;
    };
    const v = json.parseOrNull(a, cmd.arg) orelse json.emptyObject();
    // "delivery" is "steer" (the default while a turn runs) or "queue".
    // The older boolean "steer" still works.
    const dv = json.str(v, "delivery");
    const steer = if (dv.len > 0) std.mem.eql(u8, dv, "steer") else json.boolean(v, "steer");
    if (dv.len > 0 and !std.mem.eql(u8, dv, "steer") and !std.mem.eql(u8, dv, "queue")) {
        cmd.status = 400;
        cmd.result = try gpa.dupe(u8, "{\"error\":\"delivery must be steer or queue\"}");
        return false;
    }
    const spec = (try parsePromptSpec(srv, a, k, cmd, info.id, v)) orelse return false;
    if (!steer and !spec.wait and k.scopeOf(info.id) != null) {
        const qid = inbox.add(srv.io, k.store.db, a, info.id, json.str(v, "id"), "queue", cmd.arg, util.nowNs(srv.io)) catch {
            cmd.status = 500;
            cmd.result = try gpa.dupe(u8, "{\"error\":\"out of memory\"}");
            return false;
        };
        srv.notifyInbox(info.id, "{\"op\":\"added\"}");
        cmd.status = 202;
        cmd.result = try std.fmt.allocPrint(gpa, "{{\"session_id\":{f},\"queued\":true,\"prompt_id\":{f}}}", .{
            json.fmtString(info.id), json.fmtString(qid),
        });
        return false;
    }
    if (steer and k.scopeOf(info.id) != null) {
        const qid = inbox.add(srv.io, k.store.db, a, info.id, json.str(v, "id"), "steer", cmd.arg, util.nowNs(srv.io)) catch {
            cmd.status = 500;
            cmd.result = try gpa.dupe(u8, "{\"error\":\"out of memory\"}");
            return false;
        };
        srv.notifyInbox(info.id, "{\"op\":\"added\"}");
        cmd.status = 200;
        cmd.steered = true;
        cmd.result = try std.fmt.allocPrint(gpa, "{{\"session_id\":{f},\"steered\":true,\"pending\":true,\"prompt_id\":{f}}}", .{
            json.fmtString(info.id), json.fmtString(qid),
        });
        return false;
    }
    return startPromptCmd(srv, a, k, cmd, info.id, spec, steer);
}

/// PATCH /v1/sessions/{id}/inbox/{prompt_id}: changes a pending prompt's
/// delivery. Steering while the turn runs leaves it pending for the next step;
/// when the session is idle it wakes a turn now.
fn execInboxPatch(srv: *Server, a: Allocator, k: *Kernel, cmd: *Cmd) Allocator.Error!bool {
    const gpa = srv.gpa;
    const v = json.parseOrNull(a, cmd.arg) orelse json.emptyObject();
    const qid = json.str(v, "id");
    const delivery = json.str(v, "delivery");
    if (!std.mem.eql(u8, delivery, "steer") and !std.mem.eql(u8, delivery, "queue")) {
        cmd.status = 400;
        cmd.result = try gpa.dupe(u8, "{\"error\":\"delivery must be steer or queue\"}");
        return false;
    }
    if (std.mem.eql(u8, delivery, "steer") and k.scopeOf(cmd.sid) == null) {
        // No turn to steer: this is the wake for a stopped session.
        const taken = inbox.takeById(k.store.db, a, cmd.sid, qid) catch null orelse {
            cmd.status = 404;
            cmd.result = try gpa.dupe(u8, "{\"error\":{\"code\":\"not_found\",\"message\":\"no such prompt in the inbox\"}}");
            return false;
        };
        srv.notifyInbox(cmd.sid, "{\"op\":\"changed\"}");
        var sub: Cmd = .{ .kind = .prompt, .sid = cmd.sid, .arg = taken.body };
        _ = try exec(srv, a, &sub);
        cmd.status = sub.status;
        cmd.steered = sub.steered;
        cmd.result = sub.result;
        return false;
    }
    const ok = inbox.setDelivery(k.store.db, cmd.sid, qid, delivery) catch {
        cmd.status = 500;
        cmd.result = try gpa.dupe(u8, "{\"error\":\"store error\"}");
        return false;
    };
    if (!ok) {
        cmd.status = 404;
        cmd.result = try gpa.dupe(u8, "{\"error\":{\"code\":\"not_found\",\"message\":\"no such prompt in the inbox\"}}");
        return false;
    }
    srv.notifyInbox(cmd.sid, "{\"op\":\"changed\"}");
    cmd.status = 200;
    cmd.result = try std.fmt.allocPrint(gpa, "{{\"session_id\":{f},\"prompt_id\":{f},\"delivery\":{f},\"pending\":{}}}", .{
        json.fmtString(cmd.sid), json.fmtString(qid), json.fmtString(delivery), std.mem.eql(u8, delivery, "steer"),
    });
    return false;
}

/// Runs a command on the main thread. Returns true when the command's
/// `done` is set later (a prompt that waits for its turn).
fn exec(srv: *Server, a: Allocator, cmd: *Cmd) Allocator.Error!bool {
    const k = srv.k;
    const gpa = srv.gpa;
    switch (cmd.kind) {
        .cancel => {
            const ok = k.cancelSession(cmd.sid);
            cmd.status = if (ok) 202 else 409;
            cmd.result = try gpa.dupe(u8, if (ok) "{\"ok\":true}" else "{\"error\":\"no turn is running on this session\"}");
        },
        .children => {
            var b: std.ArrayList(u8) = .empty;
            try b.appendSlice(a, "{\"children\":[");
            for (k.store.children(a, cmd.sid) catch &.{}, 0..) |c, i| {
                var state: []const u8 = "done";
                for (k.agents.children.items) |live| if (std.mem.eql(u8, live.id, c.id)) {
                    state = @tagName(live.state);
                };
                if (i > 0) try b.append(a, ',');
                try b.print(a, "{{\"id\":{f},\"agent\":{f},\"title\":{f},\"state\":\"{s}\",\"events\":{d},\"spawn_event\":{f}}}", .{
                    json.fmtString(c.id), json.fmtString(c.agent), json.fmtString(c.title), state, c.n_events, json.fmtString(c.spawn_event),
                });
            }
            try b.appendSlice(a, "]}");
            cmd.result = try gpa.dupe(u8, b.items);
        },
        .jobs => {
            // Live shells on the main thread: the registry has no lock, and
            // only this thread starts or finishes one.
            var b: std.ArrayList(u8) = .empty;
            try b.appendSlice(a, "{\"jobs\":[");
            var n: usize = 0;
            for (k.shells.list.items) |sh| {
                if (sh.done.load(.acquire)) continue;
                const mine = std.mem.eql(u8, sh.owner, cmd.sid) or std.mem.eql(u8, sh.started_by, cmd.sid);
                if (!mine) continue;
                if (n > 0) try b.append(a, ',');
                try b.print(a, "{{\"id\":{f},\"kind\":\"shell\",\"status\":\"running\",\"summary\":{f},\"started_ns\":{d}}}", .{
                    json.fmtString(sh.id), json.fmtString(sh.command), sh.started_ns,
                });
                n += 1;
            }
            try b.appendSlice(a, "]}");
            cmd.result = try gpa.dupe(u8, b.items);
        },
        .new => {
            const sid = k.store.createSession(a, if (cmd.arg.len > 0) cmd.arg else k.cfg.cwd, .{}) catch {
                cmd.status = 500;
                cmd.result = try std.fmt.allocPrint(gpa, "{{\"error\":{f}}}", .{json.fmtString(k.store.errmsg())});
                return false;
            };
            cmd.result = try std.fmt.allocPrint(gpa, "{{\"id\":{f}}}", .{json.fmtString(sid)});
        },
        .prompt => return execPrompt(srv, a, k, cmd),
        .inbox_patch => return execInboxPatch(srv, a, k, cmd),
        .compact => {
            const info = (k.store.getSession(a, cmd.sid) catch null) orelse {
                cmd.status = 404;
                cmd.result = try gpa.dupe(u8, "{\"error\":\"no such session\"}");
                return false;
            };
            if (k.scopeOf(info.id) != null) {
                cmd.status = 409;
                cmd.result = try gpa.dupe(u8, "{\"error\":\"the session is busy\"}");
                return false;
            }
            const has_parent = k.store.headHasParent(info.id) catch false;
            if (!has_parent) {
                cmd.status = 409;
                cmd.result = try gpa.dupe(u8, "{\"error\":\"nothing to compact yet\"}");
                return false;
            }
            const model_ref = k.sessionLastModel(a, info.id);
            var model = k.model;
            if (model_ref.len > 0) {
                if (k.catalog.resolve(model_ref)) |m| model = m;
            }
            const focus = json.str(json.parseOrNull(a, cmd.arg) orelse json.emptyObject(), "focus");
            const text = if (focus.len > 0)
                try std.fmt.allocPrint(a, "/compact {s}", .{focus})
            else
                "/compact";
            const run_state = try gpa.create(Running);
            run_state.* = .{ .srv = srv, .cmd = null, .sid = try gpa.dupe(u8, info.id), .model = try model.ref(gpa) };
            run_state.turn = agent.startPrompt(k, .{ .sid = info.id, .text = text, .model = model }, .init(run_state, Running.done)) catch |e| {
                gpa.free(run_state.sid);
                gpa.free(run_state.model);
                gpa.destroy(run_state);
                cmd.status = if (e == error.Busy) 409 else 500;
                cmd.result = try gpa.dupe(u8, switch (e) {
                    error.Busy => "{\"error\":\"the session is busy\"}",
                    error.OutOfMemory => "{\"error\":\"out of memory\"}",
                    error.Store => "{\"error\":\"store error\"}",
                });
                return false;
            };
            cmd.status = 202;
            cmd.result = try std.fmt.allocPrint(gpa, "{{\"session_id\":{f},\"status\":\"compacting\"}}", .{json.fmtString(info.id)});
        },
        .agents => {            var b: std.ArrayList(u8) = .empty;
            try b.appendSlice(a, "{\"agents\":[");
            for (k.agents.profiles.items, 0..) |p, i| {
                if (i > 0) try b.append(a, ',');
                const mode = if (p.mode) |m| @tagName(m) else "";
                try b.print(a, "{{\"name\":{f},\"description\":{f},\"model\":{f},\"effort\":{f},\"mode\":{f},\"spawn\":{},\"background\":{},\"worktree\":{},\"context\":{f}}}", .{
                    json.fmtString(p.name), json.fmtString(p.description), json.fmtString(p.model), json.fmtString(p.effort),
                    json.fmtString(mode), p.spawn, p.background, p.worktree, json.fmtString(@tagName(p.context)),
                });
            }
            try b.appendSlice(a, "]}");
            cmd.result = try gpa.dupe(u8, b.items);
        },
        .skills => {
            var b: std.ArrayList(u8) = .empty;
            try b.appendSlice(a, "{\"skills\":[");
            for (k.skills.list.items, 0..) |sk, i| {
                if (i > 0) try b.append(a, ',');
                try b.print(a, "{{\"name\":{f},\"description\":{f},\"dir\":{f},\"path\":{f}}}", .{
                    json.fmtString(sk.name), json.fmtString(sk.description), json.fmtString(sk.dir), json.fmtString(sk.path),
                });
            }
            try b.appendSlice(a, "]}");
            cmd.result = try gpa.dupe(u8, b.items);
        },
        .rename_session => {
            const v = json.parseOrNull(a, cmd.arg) orelse json.emptyObject();
            const title = std.mem.trim(u8, json.str(v, "title"), " \t\r\n");
            if (title.len == 0) {
                cmd.status = 400;
                cmd.result = try gpa.dupe(u8, "{\"error\":\"title is required\"}");
                return false;
            }
            if (!k.store.renameSession(cmd.sid, title)) {
                cmd.status = 404;
                cmd.result = try gpa.dupe(u8, "{\"error\":\"no such session\"}");
                return false;
            }
            cmd.result = try gpa.dupe(u8, "{\"ok\":true}");
        },
        .fork_session => {
            const v = json.parseOrNull(a, cmd.arg) orelse json.emptyObject();
            const sh = (k.store.getSessionHead(a, cmd.sid) catch null) orelse {
                cmd.status = 404;
                cmd.result = try gpa.dupe(u8, "{\"error\":\"no such session\"}");
                return false;
            };
            const requested = json.str(v, "event_id");
            const event_id = if (requested.len > 0) requested else sh.head;
            const title = std.mem.trim(u8, json.str(v, "title"), " \t\r\n");
            const sid = k.store.forkSession(a, cmd.sid, event_id, title) catch |e| {
                cmd.status = if (e == error.NotFound) 404 else 500;
                cmd.result = try std.fmt.allocPrint(gpa, "{{\"error\":{f}}}", .{
                    json.fmtString(if (e == error.NotFound) "event not in this session" else "store error"),
                });
                return false;
            };
            cmd.result = try std.fmt.allocPrint(gpa, "{{\"id\":{f},\"session_id\":{f},\"parent_session\":{f},\"head\":{f}}}", .{
                json.fmtString(sid), json.fmtString(sid), json.fmtString(cmd.sid), json.fmtString(event_id),
            });        },
        .move_session => {
            const v = json.parseOrNull(a, cmd.arg) orelse json.emptyObject();
            const cwd = projectPath(srv, a, json.str(v, "cwd")) catch |e| {
                cmd.status = 400;
                cmd.result = try std.fmt.allocPrint(gpa, "{{\"error\":{f}}}", .{json.fmtString(switch (e) {
                    error.NotAbsolute => "cwd must be absolute (or start with ~)",
                    error.NotADirectory => "cwd is not a directory",
                    error.OutOfMemory => "out of memory",
                })});
                return false;
            };
            if (k.scopeOf(cmd.sid) != null) {
                cmd.status = 409;
                cmd.result = try gpa.dupe(u8, "{\"error\":\"the session is busy\"}");
                return false;
            }
            const n = k.store.moveSession(a, cmd.sid, cwd) catch {
                cmd.status = 500;
                cmd.result = try gpa.dupe(u8, "{\"error\":\"store error\"}");
                return false;
            };
            if (n == 0) {
                cmd.status = 404;
                cmd.result = try gpa.dupe(u8, "{\"error\":\"no such session\"}");
                return false;
            }
            cmd.result = try std.fmt.allocPrint(gpa, "{{\"moved\":{d},\"cwd\":{f}}}", .{ n, json.fmtString(cwd) });
        },
        .delete_session => {
            var inner: std.heap.ArenaAllocator = .init(gpa);
            defer inner.deinit();
            const n = k.store.deleteSession(inner.allocator(), cmd.sid) catch {
                cmd.status = 500;
                cmd.result = try gpa.dupe(u8, "{\"error\":\"store error\"}");
                return false;
            };
            cmd.result = try std.fmt.allocPrint(gpa, "{{\"deleted\":{d}}}", .{n});
        },
        .rules => {
            var b: std.ArrayList(u8) = .empty;
            try b.appendSlice(a, "{\"rules\":[");
            var n: usize = 0;
            for (k.cfg.permissions.rules.items) |r| {
                if (n > 0) try b.append(a, ',');
                try b.print(a, "{{\"effect\":{f},\"rule\":{f},\"tool\":{f},\"trusted\":{},\"spec\":", .{
                    json.fmtString(@tagName(r.effect)), json.fmtString(r.text), json.fmtString(r.tool), r.trusted,
                });
                if (r.spec) |s| try b.print(a, "{f}", .{json.fmtString(s)}) else try b.appendSlice(a, "null");
                try b.append(a, '}');
                n += 1;
            }
            try b.appendSlice(a, "]}");
            cmd.result = try gpa.dupe(u8, b.items);
        },
        .rule_add => {
            const v = json.parseOrNull(a, cmd.arg) orelse json.emptyObject();
            var why: []const u8 = "";
            const rq = ruleRequest(srv, a, v, &why) orelse {
                cmd.status = 400;
                cmd.result = try std.fmt.allocPrint(gpa, "{{\"error\":{f}}}", .{json.fmtString(why)});
                return false;
            };
            // The live set outlives this request: copy the text into the kernel
            // arena, or the rule points at freed memory.
            const ka = k.arena.allocator();
            const owned = ka.dupe(u8, rq.text) catch {
                cmd.status = 500;
                cmd.result = try gpa.dupe(u8, "{\"error\":\"out of memory\"}");
                return false;
            };
            var r = rules.parse(rq.effect, owned) catch unreachable;
            r.trusted = true;
            k.cfg.permissions.add(ka, r) catch {
                cmd.status = 500;
                cmd.result = try gpa.dupe(u8, "{\"error\":\"out of memory\"}");
                return false;
            };
            const edit = if (rq.project)
                config.editProjectRule(a, srv.io, k.env, rq.cwd, rq.name, rq.raw, rq.text, .add)
            else
                config.editUserRule(a, srv.io, k.env, rq.name, rq.raw, rq.text, .add);
            const done = edit catch |e| {
                cmd.status = 500;
                cmd.result = try std.fmt.allocPrint(gpa, "{{\"error\":{f},\"applied\":true}}", .{json.fmtString(@errorName(e))});
                return false;
            };
            cmd.result = try std.fmt.allocPrint(gpa, "{{\"effect\":{f},\"rule\":{f},\"scope\":{f},\"saved_to\":{f}}}", .{
                json.fmtString(@tagName(rq.effect)), json.fmtString(r.text),
                json.fmtString(if (rq.project) "project" else "user"), json.fmtString(done.path),
            });
        },
        .rule_remove => {
            const v = json.parseOrNull(a, cmd.arg) orelse json.emptyObject();
            var why: []const u8 = "";
            const rq = ruleRequest(srv, a, v, &why) orelse {
                cmd.status = 400;
                cmd.result = try std.fmt.allocPrint(gpa, "{{\"error\":{f}}}", .{json.fmtString(why)});
                return false;
            };
            const edit = if (rq.project)
                config.editProjectRule(a, srv.io, k.env, rq.cwd, rq.name, rq.raw, rq.text, .remove)
            else
                config.editUserRule(a, srv.io, k.env, rq.name, rq.raw, rq.text, .remove);
            const done = edit catch |e| {
                cmd.status = 500;
                cmd.result = try std.fmt.allocPrint(gpa, "{{\"error\":{f}}}", .{json.fmtString(@errorName(e))});
                return false;
            };
            const live = k.cfg.permissions.remove(rq.effect, rq.text);
            if (!done.changed and !live) {
                cmd.status = 404;
                cmd.result = try gpa.dupe(u8, "{\"error\":\"no such rule\"}");
                return false;
            }
            cmd.result = try std.fmt.allocPrint(gpa, "{{\"removed\":true,\"live\":{},\"saved_to\":{f}}}", .{
                live, json.fmtString(done.path),
            });
        },
        .add_project, .remove_project => {
            const r = if (cmd.kind == .add_project) k.store.addProject(cmd.arg) else k.store.removeProject(cmd.arg);
            r catch {
                cmd.status = 500;
                cmd.result = try std.fmt.allocPrint(gpa, "{{\"error\":{f}}}", .{json.fmtString(k.store.errmsg())});
                return false;
            };
            cmd.result = try std.fmt.allocPrint(gpa, "{{\"path\":{f}}}", .{json.fmtString(cmd.arg)});
        },
        .models => {
            k.refreshCatalogInBackground();
            if (srv.opts.models) |f| {
                cmd.result = try gpa.dupe(u8, try f(k, a));
                return false;
            }
            var b: std.ArrayList(u8) = .empty;
            try b.print(a, "{{\"current\":{f},\"effort\":{f},\"fast\":{},\"models\":[", .{ json.fmtString(try k.model.ref(a)), json.fmtString(k.cfg.effort), k.cfg.fast });
            var n: usize = 0;
            for (k.catalog.providers.values()) |p| for (p.models.values()) |m| {
                if (m.api == .unsupported) continue;
                try b.print(a, "{s}{{\"id\":{f},\"name\":{f},\"provider\":{f},\"provider_name\":{f},\"connected\":true,", .{ if (n > 0) "," else "", json.fmtString(try m.ref(a)), json.fmtString(m.name), json.fmtString(p.id), json.fmtString(p.name) });
                try modelCaps(&b, a, m);
                try b.append(a, '}');
                n += 1;
            };
            try b.appendSlice(a, "]}");
            cmd.result = try gpa.dupe(u8, b.items);
        },
        .commands => {
            var b: std.ArrayList(u8) = .empty;
            try b.appendSlice(a, "{\"commands\":[");
            var n: usize = 0;
            for (commands.builtin) |c| {
                try b.print(a, "{s}{{\"name\":{f},\"description\":{f},\"argument_hint\":{f},\"source\":\"builtin\"}}", .{ if (n > 0) "," else "", json.fmtString(c.name), json.fmtString(c.description), json.fmtString(c.args) });
                n += 1;
            }
            for (k.commands.list.items) |c| try b.print(a, ",{{\"name\":{f},\"description\":{f},\"argument_hint\":{f},\"source\":{f}}}", .{ json.fmtString(c.name), json.fmtString(c.description), json.fmtString(c.argument_hint), json.fmtString(c.source) });
            for (k.skills.list.items) |sk| try b.print(a, ",{{\"name\":{f},\"description\":{f},\"argument_hint\":\"[task]\",\"source\":{f}}}", .{ json.fmtString(sk.name), json.fmtString(sk.description), json.fmtString(sk.path) });
            try b.appendSlice(a, "]}");
            cmd.result = try gpa.dupe(u8, b.items);
        },
        .rewind => {
            const v = json.parseOrNull(a, cmd.arg) orelse json.emptyObject();
            const ev = (k.store.getEvent(a, json.str(v, "event_id")) catch null) orelse return notInSession(srv, cmd);
            if (cmd.sid.len > 0 and !std.mem.startsWith(u8, ev.session_id, cmd.sid)) return notInSession(srv, cmd);
            if (k.scopeOf(ev.session_id) != null) {
                cmd.status = 409;
                cmd.result = try gpa.dupe(u8, "{\"error\":\"the session is busy\"}");
                return false;
            }
            const res = rewind.rewind(k, a, ev.session_id, ev.id, .{ .files = json.boolOr(v, "files", true), .force = json.boolean(v, "force") }) catch return notInSession(srv, cmd);
            const o = res.outcome;
            cmd.result = try std.fmt.allocPrint(gpa, "{{\"session_id\":{f},\"head\":{f},\"restored\":{f},\"conflicts\":{f},\"failed\":{f}}}", .{
                json.fmtString(ev.session_id), json.fmtString(ev.id), json.fmtValue(try json.from(a, o.restored)), json.fmtValue(try json.from(a, o.conflicts)), json.fmtValue(try json.from(a, o.failed)),
            });
        },
        .@"export" => {
            const data = checkpoint.exportSession(k, a, cmd.sid) catch |e| {
                cmd.status = 404;
                cmd.result = try std.fmt.allocPrint(gpa, "{{\"error\":{f}}}", .{json.fmtString(errorText(e))});
                return false;
            };
            cmd.result = try gpa.dupe(u8, data);
        },
        .import => {
            const sid = checkpoint.importSession(k, a, cmd.arg, "") catch |e| {
                cmd.status = 400;
                cmd.result = try std.fmt.allocPrint(gpa, "{{\"error\":{f}}}", .{json.fmtString(errorText(e))});
                return false;
            };
            cmd.result = try std.fmt.allocPrint(gpa, "{{\"id\":{f}}}", .{json.fmtString(sid)});
        },
    }
    return false;
}

fn notInSession(srv: *Server, cmd: *Cmd) Allocator.Error!bool {
    cmd.status = 404;
    cmd.result = try srv.gpa.dupe(u8, "{\"error\":\"no such event in this session\"}");
    return false;
}

fn errorText(e: anyerror) []const u8 {
    return switch (e) {
        error.NoSession, error.NotFound => "no such session",
        error.NotACheckpoint => "not an oi checkpoint",
        error.NoSessionId => "checkpoint has no session id",
        error.SessionExists => "that session already exists in this store",
        else => @errorName(e),
    };
}

/// Queues a command for the main thread and waits for it. The caller frees
/// `cmd.result` with gpa.
fn submit(srv: *Server, cmd: *Cmd) void {
    srv.cmd_mu.lockUncancelable(srv.io);
    srv.cmds.append(srv.gpa, cmd) catch {
        srv.cmd_mu.unlock(srv.io);
        cmd.status = 500;
        return;
    };
    srv.cmd_mu.unlock(srv.io);
    srv.cmd_cond.signal(srv.io);
    srv.k.wake();
    cmd.done.waitUncancelable(srv.io);
}

// ---- connections ----------------------------------------------------------------

fn acceptLoop(srv: *Server, listener: *net.Server) void {
    while (true) {
        const stream = listener.accept(srv.io) catch |e| switch (e) {
            error.Canceled => return,
            else => continue,
        };
        srv.conns.concurrent(srv.io, connection, .{ srv, stream }) catch {
            stream.close(srv.io);
        };
    }
}

/// The parts of a request the routes need, copied out of the head buffer.
const Req = struct {
    method: http.Method,
    path: []const u8,
    query: []const u8,
    host: []const u8 = "",
    authorization: []const u8 = "",
    accept_encoding: []const u8 = "",
    origin: []const u8 = "",
    range: []const u8 = "",
    cookie: []const u8 = "",
    sec_fetch_site: []const u8 = "",
    sec_fetch_mode: []const u8 = "",
    body: []const u8 = "",
};

fn connection(srv: *Server, stream: net.Stream) void {
    const io = srv.io;
    defer stream.close(io);
    var arena: std.heap.ArenaAllocator = .init(srv.gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var in_buf: [16 * 1024]u8 = undefined;
    var out_buf: [8 * 1024]u8 = undefined;
    var sr = stream.reader(io, &in_buf);
    var sw = stream.writer(io, &out_buf);
    var hs = http.Server.init(&sr.interface, &sw.interface);
    var request = hs.receiveHead() catch return;

    const target = a.dupe(u8, request.head.target) catch return;
    const q = std.mem.findScalar(u8, target, '?');
    var req: Req = .{
        .method = request.head.method,
        .path = if (q) |i| target[0..i] else target,
        .query = if (q) |i| target[i + 1 ..] else "",
    };
    var it = request.iterateHeaders();
    while (it.next()) |h| {
        if (std.ascii.eqlIgnoreCase(h.name, "host")) req.host = a.dupe(u8, h.value) catch return;
        if (std.ascii.eqlIgnoreCase(h.name, "authorization")) req.authorization = a.dupe(u8, h.value) catch return;
        if (std.ascii.eqlIgnoreCase(h.name, "accept-encoding")) req.accept_encoding = a.dupe(u8, h.value) catch return;
        if (std.ascii.eqlIgnoreCase(h.name, "origin")) req.origin = a.dupe(u8, h.value) catch return;
        if (std.ascii.eqlIgnoreCase(h.name, "range")) req.range = a.dupe(u8, h.value) catch return;
        if (std.ascii.eqlIgnoreCase(h.name, "cookie")) req.cookie = a.dupe(u8, h.value) catch return;
        if (std.ascii.eqlIgnoreCase(h.name, "sec-fetch-site")) req.sec_fetch_site = a.dupe(u8, h.value) catch return;
        if (std.ascii.eqlIgnoreCase(h.name, "sec-fetch-mode")) req.sec_fetch_mode = a.dupe(u8, h.value) catch return;
    }
    const has_body = request.head.content_length != null or request.head.transfer_encoding == .chunked;
    if ((request.head.content_length orelse 0) > max_body) {
        return respondJson(&request, 413, "{\"error\":\"request body over 32 MB\"}");
    }
    if (has_body) {
        var body_buf: [8192]u8 = undefined;
        const r = request.readerExpectContinue(&body_buf) catch return;
        req.body = r.allocRemaining(a, .limited(max_body)) catch return respondJson(&request, 413, "{\"error\":\"request body over 32 MB\"}");
    }
    route(srv, a, &request, req);
}

const max_body = 32 * 1024 * 1024;

fn respond(request: *http.Server.Request, status: u16, content_type: []const u8, body: []const u8) void {
    request.respond(body, .{
        .status = @fromBackingInt(@intCast(status)),
        .keep_alive = false,
        .extra_headers = &.{.{ .name = "content-type", .value = content_type }},
    }) catch {};
}

fn respondJson(request: *http.Server.Request, status: u16, body: []const u8) void {
    respond(request, status, "application/json", body);
}

/// True for the names a browser uses for this machine.
/// Browsers name the page that made a request in Origin. Allowed: none (not
/// a browser, or a top-level navigation), this server itself, and pages
/// served from this machine (a dev server proxying the API).
fn originAllowed(origin: []const u8, host: []const u8) bool {
    if (origin.len == 0) return true;
    // "null" (sandboxed frames, file://) is someone else's page
    const sep = std.mem.find(u8, origin, "://") orelse return false;
    const o = origin[sep + 3 ..];
    if (std.ascii.eqlIgnoreCase(o, host)) return true;
    return std.ascii.eqlIgnoreCase(hostName(o), "localhost") or std.mem.eql(u8, hostName(o), "127.0.0.1") or std.mem.eql(u8, hostName(o), "[::1]");
}

test originAllowed {
    try std.testing.expect(originAllowed("", "127.0.0.1:4096"));
    try std.testing.expect(originAllowed("http://127.0.0.1:4096", "127.0.0.1:4096"));
    try std.testing.expect(originAllowed("http://localhost:5173", "127.0.0.1:4096"));
    try std.testing.expect(originAllowed("http://192.168.1.5:4096", "192.168.1.5:4096"));
    try std.testing.expect(!originAllowed("https://evil.example", "127.0.0.1:4096"));
    try std.testing.expect(!originAllowed("http://localhost.evil.example", "127.0.0.1:4096"));
    try std.testing.expect(!originAllowed("null", "127.0.0.1:4096"));
}

/// An address of this machine other devices may reach.
const NetAddr = struct {
    ip: []const u8,
    /// In Tailscale's range (100.64.0.0/10).
    tailscale: bool,
};

/// This machine's IPv4 addresses on interfaces that are up, loopback
/// excluded (empty where interfaces cannot be listed).
fn networkAddrs(a: Allocator) []const NetAddr {
    if (builtin.os.tag == .windows) return &.{};
    return posixAddrs(a) catch &.{};
}

// struct ifaddrs: the same layout on Linux (glibc, musl) and the BSDs
const Ifaddrs = extern struct {
    next: ?*Ifaddrs,
    name: [*:0]const u8,
    flags: c_uint,
    addr: ?*std.c.sockaddr,
    netmask: ?*std.c.sockaddr,
    ifu: ?*anyopaque,
    data: ?*anyopaque,
};
extern "c" fn getifaddrs(list: *?*Ifaddrs) c_int;
extern "c" fn freeifaddrs(list: ?*Ifaddrs) void;

fn posixAddrs(a: Allocator) Allocator.Error![]const NetAddr {
    const iff_up = 0x1;
    const iff_loopback = 0x8;
    var list: ?*Ifaddrs = null;
    if (getifaddrs(&list) != 0) return &.{};
    defer freeifaddrs(list);
    var out: std.ArrayList(NetAddr) = .empty;
    var it = list;
    while (it) |ifa| : (it = ifa.next) {
        const sa = ifa.addr orelse continue;
        if (sa.family != std.c.AF.INET) continue;
        if (ifa.flags & iff_up == 0 or ifa.flags & iff_loopback != 0) continue;
        // container and VM bridges: other devices never reach them
        const name = std.mem.span(ifa.name);
        const virtual = [_][]const u8{ "docker", "br-", "veth", "virbr", "cni", "flannel", "podman" };
        if (for (virtual) |v| {
            if (std.mem.startsWith(u8, name, v)) break true;
        } else false) continue;
        const in: *const std.c.sockaddr.in = @ptrCast(@alignCast(sa));
        const b = std.mem.asBytes(&in.addr);
        try out.append(a, .{
            .ip = try std.fmt.allocPrint(a, "{d}.{d}.{d}.{d}", .{ b[0], b[1], b[2], b[3] }),
            .tailscale = b[0] == 100 and b[1] & 0xc0 == 64,
        });
    }
    // the LAN first, Tailscale after, like vite
    std.mem.sort(NetAddr, out.items, {}, struct {
        fn lt(_: void, x: NetAddr, y: NetAddr) bool {
            return !x.tailscale and y.tailscale;
        }
    }.lt);
    return out.items;
}

/// The Host header without its port (IPv6 literals keep their brackets).
fn hostName(host: []const u8) []const u8 {
    if (host.len == 0) return host;
    if (host[0] == '[') return host[0 .. (std.mem.findScalar(u8, host, ']') orelse host.len - 1) + 1];
    return if (std.mem.findScalarLast(u8, host, ':')) |i| host[0..i] else host;
}

/// Loopback always; listening beyond it, also IP literals (DNS rebinding
/// needs a name) and the names given with --allow-host.
fn hostAllowed(exposed: bool, allow_hosts: []const []const u8, tunnel_host: []const u8, host: []const u8) bool {
    if (isLoopbackHost(host)) return true;
    const name = hostName(host);
    // The tunnel forwards the public hostname to a loopback listener, so this
    // one name is trusted even when nothing else is exposed.
    if (tunnel_host.len > 0 and std.ascii.eqlIgnoreCase(tunnel_host, name)) return true;
    if (!exposed) return false;
    const bare = std.mem.trim(u8, name, "[]");
    if (net.IpAddress.parse(bare, 0)) |_| return true else |_| {}
    for (allow_hosts) |h| if (std.ascii.eqlIgnoreCase(h, name)) return true;
    return false;
}

test hostAllowed {
    const allow = [_][]const u8{"box.tail1234.ts.net"};
    try std.testing.expect(hostAllowed(false, &allow, "", "localhost:4096"));
    try std.testing.expect(!hostAllowed(false, &allow, "", "192.168.1.5:4096"));
    try std.testing.expect(hostAllowed(true, &allow, "", "192.168.1.5:4096"));
    try std.testing.expect(hostAllowed(true, &allow, "", "[fd7a::1]:4096"));
    try std.testing.expect(hostAllowed(true, &allow, "", "Box.tail1234.ts.net:4096"));
    try std.testing.expect(!hostAllowed(true, &allow, "", "evil.example:4096"));
    try std.testing.expect(hostAllowed(false, &allow, "abc.opentunnel.xyz", "abc.opentunnel.xyz:443"));
    try std.testing.expect(hostAllowed(false, &allow, "ABC.opentunnel.xyz", "abc.opentunnel.xyz"));
    try std.testing.expect(!hostAllowed(false, &allow, "abc.opentunnel.xyz", "other.opentunnel.xyz"));
}

pub fn isLoopbackHost(host: []const u8) bool {
    if (host.len == 0) return true;
    // strip the port; IPv6 literals keep their brackets
    const name = if (host[0] == '[')
        host[0 .. (std.mem.findScalar(u8, host, ']') orelse host.len - 1) + 1]
    else if (std.mem.findScalarLast(u8, host, ':')) |i| host[0..i] else host;
    const ok = [_][]const u8{ "127.0.0.1", "localhost", "[::1]" };
    for (ok) |o| if (std.mem.eql(u8, name, o)) return true;
    return false;
}

pub fn queryParam(query: []const u8, key: []const u8) []const u8 {
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |kv| {
        const eq = std.mem.findScalar(u8, kv, '=') orelse continue;
        if (eq > 0 and std.mem.eql(u8, kv[0..eq], key)) return kv[eq + 1 ..];
    }
    return "";
}

fn route(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    if (!hostAllowed(srv.exposed, srv.opts.allow_hosts, srv.tunnelHost(), req.host)) return respondJson(request, 403, "{\"error\":\"bad Host header\"}");
    if (std.mem.eql(u8, req.path, "/health")) {
        const body = std.fmt.allocPrint(a, "{{\"ok\":true,\"name\":\"oi\",\"version\":{f},\"token\":{}}}", .{ json.fmtString(version), srv.token.len > 0 }) catch return;
        return respondJson(request, 200, body);
    }
    if (srv.opts.web and req.method == .GET and isWebRoute(req.path)) return webPage(a, request, req);
    // a browser on another site: never, token or not (CSRF)
    if (!originAllowed(req.origin, req.host)) return respondJson(request, 403, "{\"error\":\"cross-site request refused\"}");
    // the versioned API and the pairing link carry their own auth
    if (isApiPath(req.path)) return routeApi(srv, a, request, req);
    if (srv.token.len > 0) {
        const bearer = std.fmt.allocPrint(a, "Bearer {s}", .{srv.token}) catch return;
        if (!std.mem.eql(u8, req.authorization, bearer) and !std.mem.eql(u8, queryParam(req.query, "token"), srv.token)) {
            return respondJson(request, 401, "{\"error\":\"missing or bad bearer token (see serve.json)\"}");
        }
    }

    var parts = std.mem.splitScalar(u8, std.mem.trim(u8, req.path, "/"), '/');
    const first = parts.next() orelse "";
    const sid = parts.next() orelse "";
    const sub = parts.next() orelse "";
    const get = req.method == .GET;
    const post = req.method == .POST;
    const patch = req.method == .PATCH;
    const del = req.method == .DELETE;
    const eql = std.mem.eql;

    if (get and eql(u8, first, "openapi.json")) return respondJson(request, 200, openapi_spec);
    if (get and eql(u8, first, "events")) return events(srv, request, queryParam(req.query, "session"));
    if (get and eql(u8, first, "commands")) return command(srv, request, .{ .kind = .commands }, 200);
    if (get and eql(u8, first, "models")) return command(srv, request, .{ .kind = .models }, 200);
    if (get and eql(u8, first, "agents")) return command(srv, request, .{ .kind = .agents }, 200);
    if (get and eql(u8, first, "branch")) return apiBranch(srv, a, request, req);
    if (eql(u8, first, "session")) {
        if (get and sid.len == 0) return withStore(srv, a, request, req.query, listSessions);
        if (post and sid.len == 0) {
            const v = json.parseOrNull(a, req.body) orelse json.emptyObject();
            return command(srv, request, .{ .kind = .new, .arg = json.str(v, "cwd") }, 201);
        }
        if (get and sub.len == 0) return withStore(srv, a, request, sid, showSession);
        if (get and eql(u8, sub, "tree")) return withStore(srv, a, request, sid, showTree);
        if (get and eql(u8, sub, "children")) return command(srv, request, .{ .kind = .children, .sid = sid }, 200);
        // via the main thread: export re-applies redaction with the live secret set
        if (get and eql(u8, sub, "checkpoint")) return command(srv, request, .{ .kind = .@"export", .sid = sid }, 200);
        if (post and eql(u8, sub, "prompt")) {
            const v = json.parseOrNull(a, req.body) orelse json.emptyObject();
            if (json.str(v, "text").len == 0 and json.arr(v, "images").len == 0 and json.arr(v, "files").len == 0) {
                return respondJson(request, 400, "{\"error\":\"text is required\"}");
            }
            return command(srv, request, .{ .kind = .prompt, .sid = sid, .arg = req.body }, 200);
        }
        if (get and eql(u8, sub, "inbox")) return withStore(srv, a, request, sid, apiInboxList);
        if (patch and eql(u8, sub, "inbox")) return apiInboxPatch(srv, a, request, req, sid, parts.next() orelse "", 200);
        if (del and eql(u8, sub, "inbox")) return apiInboxCancel(srv, a, request, sid, parts.next() orelse "");
        if (patch and sub.len == 0) return command(srv, request, .{ .kind = .rename_session, .sid = sid, .arg = req.body }, 200);
        if (del and sub.len == 0) return command(srv, request, .{ .kind = .delete_session, .sid = sid }, 200);
        if (get and eql(u8, sub, "jobs")) return command(srv, request, .{ .kind = .jobs, .sid = sid }, 200);
        if (post and eql(u8, sub, "cancel")) return command(srv, request, .{ .kind = .cancel, .sid = sid }, 202);
        if (post and eql(u8, sub, "rewind")) {
            const v = json.parseOrNull(a, req.body) orelse json.emptyObject();
            if (json.str(v, "event_id").len == 0) return respondJson(request, 400, "{\"error\":\"event_id is required\"}");
            return command(srv, request, .{ .kind = .rewind, .sid = sid, .arg = req.body }, 200);
        }
        if (post and eql(u8, sub, "fork")) return command(srv, request, .{ .kind = .fork_session, .sid = sid, .arg = req.body }, 201);
        if (post and eql(u8, sub, "move")) return command(srv, request, .{ .kind = .move_session, .sid = sid, .arg = req.body }, 200);
    }
    if (eql(u8, first, "project") and sid.len == 0) {
        if (get) return withStore(srv, a, request, "", listProjects);
        const delete = req.method == .DELETE;
        if (post or delete) {
            const v = json.parseOrNull(a, req.body) orelse json.emptyObject();
            // a removed project's directory may be gone already
            const path = (if (post) projectPath(srv, a, json.str(v, "path")) else absPath(srv, a, json.str(v, "path"))) catch |e| {
                const msg = std.fmt.allocPrint(a, "{{\"error\":{f}}}", .{json.fmtString(switch (e) {
                    error.NotAbsolute => "path must be absolute (or start with ~)",
                    error.NotADirectory => "not a directory",
                    error.OutOfMemory => "out of memory",
                })}) catch return;
                return respondJson(request, 400, msg);
            };
            return command(srv, request, .{ .kind = if (post) .add_project else .remove_project, .arg = path }, if (post) 201 else 200);
        }
    }
    if (post and eql(u8, first, "upload") and sid.len == 0) return upload(srv, a, request, req);
    if (get and eql(u8, first, "fs") and sid.len == 0) return listDirs(srv, a, request, urlDecode(a, queryParam(req.query, "path")) catch return, eql(u8, queryParam(req.query, "files"), "1"));
    if (post and eql(u8, first, "checkpoint") and sid.len == 0) return command(srv, request, .{ .kind = .import, .arg = req.body }, 201);
    if (post and eql(u8, first, "permission") and sid.len > 0) {
        const v = json.parseOrNull(a, req.body) orelse json.emptyObject();
        const decision = json.str(v, "decision");
        if (!eql(u8, decision, "allow") and !eql(u8, decision, "always") and !eql(u8, decision, "reject")) {
            return respondJson(request, 400, "{\"error\":\"decision must be allow|always|reject\"}");
        }
        srv.perm_mu.lockUncancelable(srv.io);
        const kv = srv.perms.fetchOrderedRemove(sid);
        srv.perm_mu.unlock(srv.io);
        const e = kv orelse return respondJson(request, 404, "{\"error\":\"no such permission request (answered, expired or cancelled)\"}");
        srv.gpa.free(e.key);
        srv.gpa.free(e.value.update);
        srv.k.answer(e.value.ask, if (eql(u8, decision, "allow")) .yes else if (eql(u8, decision, "always")) .always else .no);
        return respondJson(request, 200, "{\"ok\":true}");
    }
    if (get and eql(u8, first, "permission") and sid.len == 0) return listPermissions(srv, a, request);
    if (post and eql(u8, first, "question") and sid.len > 0) return answerQuestionRoute(srv, a, request, req, sid);
    if (get and eql(u8, first, "question") and sid.len == 0) return listQuestions(srv, a, request);
    respondJson(request, 404, "{\"error\":\"not found\"}");
}

/// The paths the web UI answers: the app root and a session's page.
fn isWebRoute(path: []const u8) bool {
    return std.mem.eql(u8, path, "/") or std.mem.eql(u8, path, "/index.html") or std.mem.startsWith(u8, path, "/s/");
}

// ---- /v1 API ----------------------------------------------------------------------

const api = @import("api/api.zig");
const authz = @import("api/auth.zig");

const api_unauthorized = "{\"error\":{\"code\":\"unauthorized\",\"message\":\"authentication required\"}}";
const api_not_found = "{\"error\":{\"code\":\"not_found\",\"message\":\"not found\"}}";
const api_bad_request = "{\"error\":{\"code\":\"bad_request\",\"message\":\"bad request\"}}";
const api_store_error = "{\"error\":{\"code\":\"internal\",\"message\":\"store error\"}}";

fn isApiPath(path: []const u8) bool {
    return std.mem.eql(u8, path, "/v1") or std.mem.startsWith(u8, path, "/v1/") or
        std.mem.startsWith(u8, path, "/auth/connect/");
}

fn nowSeconds(io: Io) u64 {
    const ns = util.nowNs(io);
    if (ns <= 0) return 0;
    return @intCast(@divTrunc(ns, std.time.ns_per_s));
}

/// The session cookie value, under either the port-suffixed or the plain name.
fn sessionCookie(req: Req, port: u16, a: Allocator) []const u8 {
    if (req.cookie.len == 0) return "";
    var want_buf: [32]u8 = undefined;
    const want = std.fmt.bufPrint(&want_buf, "oi_session_{d}", .{port}) catch "oi_session";
    var it = std.mem.splitScalar(u8, req.cookie, ';');
    while (it.next()) |raw| {
        const part = std.mem.trim(u8, raw, " \t");
        const eq = std.mem.findScalar(u8, part, '=') orelse continue;
        const name = std.mem.trim(u8, part[0..eq], " \t");
        const value = part[eq + 1 ..];
        if (std.mem.eql(u8, name, want) or std.mem.eql(u8, name, "oi_session")) {
            return a.dupe(u8, value) catch "";
        }
    }
    return "";
}

fn authorized(srv: *Server, a: Allocator, req: Req) bool {
    if (srv.secret.len == 0) return false;
    return authz.authorizeWith(a, srv.secret, .{
        .authorization = req.authorization,
        .query = req.query,
        .cookie = sessionCookie(req, srv.port, a),
    }, nowSeconds(srv.io), .{ .ctx = srv, .is = revokedToken });
}

/// The revocation callback handed to the auth module: true when this token is
/// one of the paired devices that were revoked.
fn revokedToken(ctx: ?*const anyopaque, token: []const u8) bool {
    const srv: *Server = @constCast(@ptrCast(@alignCast(ctx.?)));
    return srv.devices.revoked(token);
}

/// The query string of an in-flight request (the routes below only get the
/// request object, not the pre-parsed `Req`).
fn queryOf(request: *http.Server.Request) []const u8 {
    const target = request.head.target;
    const q = std.mem.findScalar(u8, target, '?') orelse return "";
    return target[q + 1 ..];
}

fn routeApi(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    // A browser page on another site may not drive the API, whatever its header.
    if (req.sec_fetch_site.len > 0 and !std.ascii.eqlIgnoreCase(req.sec_fetch_mode, "navigate") and
        (std.ascii.eqlIgnoreCase(req.sec_fetch_site, "cross-site") or std.ascii.eqlIgnoreCase(req.sec_fetch_site, "same-site")))
    {
        return respondJson(request, 403, "{\"error\":{\"code\":\"forbidden\",\"message\":\"cross-site request refused\"}}");
    }

    var it = std.mem.splitScalar(u8, std.mem.trim(u8, req.path, "/"), '/');
    const root = it.next() orelse "";
    const sub = it.next() orelse "";

    if (std.mem.eql(u8, root, "auth") and std.mem.eql(u8, sub, "connect")) {
        return pairRedeem(srv, a, request, it.next() orelse "");
    }
    if (!std.mem.eql(u8, root, "v1")) return respondJson(request, 404, api_not_found);
    if (!authorized(srv, a, req)) return respondJson(request, 401, api_unauthorized);

    const sid = it.next() orelse "";
    const leaf = it.next() orelse "";
    const get = req.method == .GET;
    const post = req.method == .POST;
    const patch = req.method == .PATCH;
    const del = req.method == .DELETE;
    const eql = std.mem.eql;

    if (eql(u8, sub, "info") and get) return apiInfo(srv, a, request);
    if (eql(u8, sub, "events") and get) return apiEvents(srv, request, a, req.query);
    if (eql(u8, sub, "health") and get) return apiHealth(srv, a, request);
    if (eql(u8, sub, "sessions")) {
        if (get and sid.len == 0) return withStore(srv, a, request, req.query, apiSessions);
        if (post and sid.len == 0) return apiSessionCreate(srv, a, request, req);
        if (get and leaf.len == 0) return withStore(srv, a, request, sid, apiSessionGet);
        if (patch and leaf.len == 0) return command(srv, request, .{ .kind = .rename_session, .sid = sid, .arg = req.body }, 200);
        if (del and leaf.len == 0) return command(srv, request, .{ .kind = .delete_session, .sid = sid }, 200);
        if (get and eql(u8, leaf, "messages")) return withStore(srv, a, request, sid, apiMessages);
        if (get and eql(u8, leaf, "inbox")) return withStore(srv, a, request, sid, apiInboxList);
        if (post and eql(u8, leaf, "prompts")) return apiPrompt(srv, a, request, req, sid);
        if (patch and eql(u8, leaf, "inbox")) return apiInboxPatch(srv, a, request, req, sid, it.next() orelse "", 200);
        if (del and eql(u8, leaf, "inbox")) return apiInboxCancel(srv, a, request, sid, it.next() orelse "");
        if (post and eql(u8, leaf, "compact")) return command(srv, request, .{ .kind = .compact, .sid = sid, .arg = req.body }, 202);
        if (post and eql(u8, leaf, "interrupt")) return command(srv, request, .{ .kind = .cancel, .sid = sid }, 202);
        if (get and eql(u8, leaf, "children")) return command(srv, request, .{ .kind = .children, .sid = sid }, 200);
        if (get and eql(u8, leaf, "jobs")) return command(srv, request, .{ .kind = .jobs, .sid = sid }, 200);
        if (get and eql(u8, leaf, "checkpoint")) return command(srv, request, .{ .kind = .@"export", .sid = sid }, 200);
        if (post and eql(u8, leaf, "fork")) return command(srv, request, .{ .kind = .fork_session, .sid = sid, .arg = req.body }, 201);
        if (post and eql(u8, leaf, "move")) return command(srv, request, .{ .kind = .move_session, .sid = sid, .arg = req.body }, 200);
    }
    if (eql(u8, sub, "models") and get) return command(srv, request, .{ .kind = .models }, 200);
    if (eql(u8, sub, "agents") and get) return command(srv, request, .{ .kind = .agents }, 200);
    if (eql(u8, sub, "skills") and get) return command(srv, request, .{ .kind = .skills }, 200);
    if (eql(u8, sub, "commands") and get) return command(srv, request, .{ .kind = .commands }, 200);
    if (eql(u8, sub, "fs")) {
        if (get and eql(u8, sid, "list")) return apiFsList(srv, a, request, req);
        if (get and eql(u8, sid, "find")) return apiFsFind(srv, a, request, req);
        if (get and eql(u8, sid, "read")) return apiFsRead(srv, a, request, req);
        if (post and eql(u8, sid, "write")) return apiFsWrite(srv, a, request, req);
        if (get and eql(u8, sid, "watch")) return apiFsWatch(srv, a, request, req);
    }
    if (get and eql(u8, sub, "branch")) return apiBranch(srv, a, request, req);
    if (eql(u8, sub, "vcs")) {
        if (get and eql(u8, sid, "status")) return apiVcsStatus(srv, a, request, req);
        if (get and eql(u8, sid, "diff")) return apiVcsDiff(srv, a, request, req);
        if (get and eql(u8, sid, "branches")) return apiVcsBranches(srv, a, request, req);
        if (post and eql(u8, sid, "init")) return apiVcsInit(srv, a, request, req);
    }
    if (eql(u8, sub, "shell")) {
        if (post and sid.len == 0) return apiShellStart(srv, a, request, req);
        if (get and sid.len == 0) return apiShellList(srv, a, request);
        if (get and sid.len > 0 and leaf.len == 0) return apiShellStatus(srv, a, request, sid);
        if (get and sid.len > 0 and eql(u8, leaf, "output")) return apiShellOutput(srv, a, request, req, sid);
        if (del and sid.len > 0 and leaf.len == 0) return apiShellKill(srv, a, request, sid);
    }
    if (eql(u8, sub, "worktrees")) {
        if (get and sid.len == 0) return apiWorktreeList(srv, a, request, req);
        if (post and sid.len == 0) return apiWorktreeAdd(srv, a, request, req);
        if (del and sid.len == 0) return apiWorktreeRemove(srv, a, request, req);
    }
    if (eql(u8, sub, "permissions")) {
        if (get and sid.len == 0) return listPermissions(srv, a, request);
        if (post and eql(u8, leaf, "reply")) return apiPermissionReply(srv, a, request, req, sid);
        if (eql(u8, sid, "rules")) {
            if (get) return command(srv, request, .{ .kind = .rules }, 200);
            if (post) return command(srv, request, .{ .kind = .rule_add, .arg = req.body }, 201);
            if (del) return command(srv, request, .{ .kind = .rule_remove, .arg = req.body }, 200);
        }
    }
    if (eql(u8, sub, "questions")) {
        if (get and sid.len == 0) return listQuestions(srv, a, request);
        if (post and eql(u8, leaf, "reply")) return apiQuestionReply(srv, a, request, req, sid);
    }
    if (eql(u8, sub, "tokens")) {
        if (get and sid.len == 0) return apiTokens(srv, a, request);
        if (del and sid.len > 0) return apiTokenRevoke(srv, request, sid);
    }
    if (eql(u8, sub, "pair") and post and sid.len == 0) return apiPair(srv, a, request);
    respondJson(request, 404, api_not_found);
}

fn apiHealth(srv: *Server, a: Allocator, request: *http.Server.Request) void {
    const body = std.fmt.allocPrint(a, "{{\"ok\":true,\"name\":\"oi\",\"version\":{f},\"token\":{}}}", .{
        json.fmtString(version), srv.secret.len > 0,
    }) catch return;
    respondJson(request, 200, body);
}

/// Appends `url` unless an equal address is already listed.
fn addUrl(a: Allocator, list: *std.ArrayList([]const u8), url: []const u8) !void {
    for (list.items) |u| if (std.mem.eql(u8, u, url)) return;
    try list.append(a, url);
}

/// The bracket form of an address that may hold colons (IPv6).
fn urlHost(a: Allocator, host: []const u8) ![]const u8 {
    if (std.mem.findScalar(u8, host, ':') == null) return host;
    return std.fmt.allocPrint(a, "[{s}]", .{host});
}

/// Every address a client may use, loopback first: the local port, the network
/// interfaces, an explicit `--host` address, and the tunnel URL when up. A phone
/// can reach every entry except loopback, which is why pair codes are minted per
/// entry rather than once for all of them.
fn serverUrls(srv: *Server, a: Allocator) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    try out.append(a, try std.fmt.allocPrint(a, "http://127.0.0.1:{d}", .{srv.port}));
    for (networkAddrs(a)) |na| {
        try addUrl(a, &out, try std.fmt.allocPrint(a, "http://{s}:{d}", .{ na.ip, srv.port }));
    }
    // 0.0.0.0 and :: name every interface, not an address a client can open.
    if (srv.exposed and srv.opts.host.len > 0 and
        !std.mem.eql(u8, srv.opts.host, "0.0.0.0") and !std.mem.eql(u8, srv.opts.host, "::"))
    {
        try addUrl(a, &out, try std.fmt.allocPrint(a, "http://{s}:{d}", .{ try urlHost(a, srv.opts.host), srv.port }));
    }
    srv.tunnel_mu.lockUncancelable(srv.io);
    const tunnel = srv.tunnel_url;
    // Only once the relay routes it: a URL advertised before the attach is a
    // link the service answers with an expiry page.
    if (tunnel.len > 0 and srv.tunnel_up.load(.acquire)) addUrl(a, &out, tunnel) catch {};
    srv.tunnel_mu.unlock(srv.io);
    return out.items;
}

fn apiInfo(srv: *Server, a: Allocator, request: *http.Server.Request) void {
    var aw: Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    // Stable across restarts and addresses: a client proves two addresses are
    // the same daemon with it. Derived from the secret, which it never reveals.
    var id_hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(srv.secret, &id_hash, .{});
    const server_id = std.fmt.bytesToHex(id_hash[0..16], .lower);
    w.print("{{\"name\":\"oi\",\"server_id\":\"{s}\",\"version\":{f},\"pid\":{d},\"port\":{d},\"urls\":[", .{
        server_id, json.fmtString(version), pid(), srv.port,
    }) catch return;
    const urls = serverUrls(srv, a) catch return;
    for (urls, 0..) |u, i| w.print("{s}{f}", .{
        if (i > 0) "," else "", json.fmtString(u),
    }) catch return;
    srv.tunnel_mu.lockUncancelable(srv.io);
    const tunnel = srv.tunnel_url;
    const up = srv.tunnel_up.load(.acquire);
    srv.tunnel_mu.unlock(srv.io);
    w.print("],\"capabilities\":[\"sessions\",\"messages\",\"prompts\",\"permissions\",\"questions\",\"models\",\"commands\",\"files\",\"vcs\"],\"tunnel\":", .{}) catch return;
    if (tunnel.len > 0 and up) {
        w.print("{f}", .{json.fmtString(tunnel)}) catch return;
    } else {
        w.writeAll("null") catch return;
    }
    w.writeAll("}") catch return;
    respondJson(request, 200, aw.written());
}

fn apiSessions(srv: *Server, s: *Store, a: Allocator, request: *http.Server.Request, _: []const u8) !void {
    const q = queryOf(request);
    const limit = std.math.clamp(std.fmt.parseInt(usize, queryParam(q, "limit"), 10) catch 50, 1, 500);
    const cwd = try urlDecode(a, queryParam(q, "cwd"));
    const list = if (cwd.len > 0) try s.listSessionsIn(a, cwd, limit) else try s.listSessions(a, limit);
    var aw: Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    try w.writeAll("{\"sessions\":[");
    for (list, 0..) |info, i| {
        if (i > 0) try w.writeByte(',');
        try w.print("{{\"id\":{f},\"title\":{f},\"cwd\":{f},\"head\":{f},\"events\":{d},\"created_ns\":{d},\"busy\":{}}}", .{
            json.fmtString(info.id), json.fmtString(info.title), json.fmtString(info.cwd), json.fmtString(info.head), info.n_events, info.created_ns, srv.isBusy(info.id),
        });
    }
    try w.writeAll("],\"next_cursor\":null}");
    respondJson(request, 200, aw.written());
}

fn apiSessionGet(srv: *Server, s: *Store, a: Allocator, request: *http.Server.Request, sid: []const u8) !void {
    const info = (try s.getSession(a, sid)) orelse return respondJson(request, 404, api_not_found);
    var aw: Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    try w.print("{{\"id\":{f},\"title\":{f},\"cwd\":{f},\"head\":{f},\"busy\":{}}}", .{
        json.fmtString(info.id), json.fmtString(info.title), json.fmtString(info.cwd), json.fmtString(info.head), srv.isBusy(info.id),
    });
    respondJson(request, 200, aw.written());
}

/// GET /v1/sessions/{id}/messages?after_seq=&limit=
fn apiMessages(_: *Server, s: *Store, a: Allocator, request: *http.Server.Request, sid: []const u8) !void {
    const info = (try s.getSession(a, sid)) orelse return respondJson(request, 404, api_not_found);
    const q = queryOf(request);
    const after = std.fmt.parseInt(usize, queryParam(q, "after_seq"), 10) catch 0;
    const limit = std.math.clamp(std.fmt.parseInt(usize, queryParam(q, "limit"), 10) catch 200, 1, 500);

    const path = try s.path(a, info.head);
    const rows = try a.alloc(api.messages.Event, path.len);
    for (path, 0..) |ev, i| rows[i] = .{
        .id = ev.id,
        .kind = ev.kind,
        .ts_ns = ev.ts_ns,
        .tokens_in = ev.tokens_in,
        .tokens_out = ev.tokens_out,
        .payload = ev.payload,
    };
    const body = try api.messages.project(a, rows, .{ .start = @min(after, rows.len), .max = limit });
    respondJson(request, 200, body);
}

/// POST /v1/sessions: create a session in a directory.
fn apiSessionCreate(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    const v = json.parseOrNull(a, req.body) orelse json.emptyObject();
    const raw = json.str(v, "cwd");
    if (raw.len > 0) {
        _ = absPath(srv, a, raw) catch return respondJson(request, 400, "{\"error\":{\"code\":\"bad_request\",\"message\":\"cwd must be absolute\"}}");
    }
    command(srv, request, .{ .kind = .new, .arg = raw }, 201);
}

/// POST /v1/sessions/{id}/prompts: start a turn. Fields pass through to the
/// kernel: text, model, effort, fast, wait, steer, images, files.
fn apiPrompt(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req, sid: []const u8) void {
    const v = json.parseOrNull(a, req.body) orelse return respondJson(request, 400, api_bad_request);
    const text = json.str(v, "text");
    const has_media = json.arr(v, "images").len > 0 or json.arr(v, "files").len > 0;
    if (text.len == 0 and !has_media) {
        return respondJson(request, 400, "{\"error\":{\"code\":\"bad_request\",\"message\":\"text is required\"}}");
    }
    command(srv, request, .{ .kind = .prompt, .sid = sid, .arg = req.body }, 202);
}

/// POST /v1/permissions/{id}/reply: allow, always, or reject.
fn apiPermissionReply(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req, id: []const u8) void {
    const v = json.parseOrNull(a, req.body) orelse json.emptyObject();
    const decision = json.str(v, "decision");
    if (!std.mem.eql(u8, decision, "allow") and !std.mem.eql(u8, decision, "always") and !std.mem.eql(u8, decision, "reject")) {
        return respondJson(request, 400, "{\"error\":{\"code\":\"bad_request\",\"message\":\"decision must be allow, always or reject\"}}");
    }
    srv.perm_mu.lockUncancelable(srv.io);
    const kv = srv.perms.fetchOrderedRemove(id);
    srv.perm_mu.unlock(srv.io);
    const e = kv orelse return respondJson(request, 404, "{\"error\":{\"code\":\"not_found\",\"message\":\"no such permission request\"}}");
    srv.gpa.free(e.key);
    srv.gpa.free(e.value.update);
    srv.k.answer(e.value.ask, if (std.mem.eql(u8, decision, "allow")) .yes else if (std.mem.eql(u8, decision, "always")) .always else .no);
    respondJson(request, 200, "{\"ok\":true}");
}

/// POST /v1/questions/{id}/reply: answers, or a dismissal with an optional
/// message the model reads.
fn apiQuestionReply(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req, id: []const u8) void {
    const v = json.parseOrNull(a, req.body) orelse json.emptyObject();
    if (!json.boolean(v, "dismiss") and json.arr(v, "answers").len == 0) {
        return respondJson(request, 400, "{\"error\":{\"code\":\"bad_request\",\"message\":\"answers or dismiss is required\"}}");
    }
    const ask_id = takeQuestion(srv, id) orelse return respondJson(request, 404, "{\"error\":{\"code\":\"not_found\",\"message\":\"no such question\"}}");
    srv.k.answerQuestion(ask_id, req.body);
    respondJson(request, 200, "{\"ok\":true}");
}

const pair_failed = "{\"error\":{\"code\":\"internal\",\"message\":\"cannot issue a code\"}}";

/// The machine name a pair reply and a QR payload carry.
fn pairDeviceName(srv: *Server) []const u8 {
    const n = util.getenv(srv.k.env, "COMPUTERNAME");
    if (n.len > 0) return n;
    const h = util.getenv(srv.k.env, "HOSTNAME");
    return if (h.len > 0) h else "oi";
}

/// Mints one code per link at `now`, so every code in the batch expires at the
/// same second. Callers copy the codes out; the store owns its slices and may
/// free them when the batch hits the capacity cap.
fn issuePairCodes(srv: *Server, a: Allocator, now: u64, n: usize) ![]const []const u8 {
    const out = try a.alloc([]const u8, n);
    srv.pair_mu.lockUncancelable(srv.io);
    defer srv.pair_mu.unlock(srv.io);
    for (out) |*slot| {
        var seed: [32]u8 = undefined;
        srv.io.random(&seed);
        const code = try authz.PairCodes.issue(&srv.pairs, now, &seed);
        slot.* = try a.dupe(u8, code);
    }
    return out;
}

/// POST /v1/pair: mint one code per link the caller will print.
///
/// A code is not bound to an address: the server accepts any outstanding code
/// on any address. Distinct codes mean opening this machine's link cannot use
/// up the code the phone's link carries. `code` and `urls` keep the old shape
/// (the loopback code, which works on every address) so older clients keep
/// printing links that work; `links` gives each printed link its own code.
fn apiPair(srv: *Server, a: Allocator, request: *http.Server.Request) void {
    const now = nowSeconds(srv.io);
    const name = pairDeviceName(srv);
    const urls = serverUrls(srv, a) catch return;

    const codes = issuePairCodes(srv, a, now, urls.len) catch
        return respondJson(request, 500, pair_failed);

    var b: std.ArrayList(u8) = .empty;
    b.print(a, "{{\"code\":{f},\"expires_in\":{d},\"name\":{f},\"urls\":[", .{
        json.fmtString(codes[0]), authz.pair_ttl_s, json.fmtString(name),
    }) catch return;
    for (urls, 0..) |url, i| b.print(a, "{s}{f}", .{
        if (i > 0) "," else "", json.fmtString(url),
    }) catch return;
    b.appendSlice(a, "],\"links\":[") catch return;
    for (urls, 0..) |url, i| b.print(a, "{s}{{\"url\":{f},\"code\":{f},\"kind\":\"{s}\"}}", .{
        if (i > 0) "," else "",
        json.fmtString(url),
        json.fmtString(codes[i]),
        if (i == 0) "local" else "remote",
    }) catch return;
    b.appendSlice(a, "]}") catch return;
    respondJson(request, 200, b.items);
}

/// GET /auth/connect/{code}: redeem a pairing code. A browser gets a cookie and
/// a redirect; anything else gets the token.
fn pairRedeem(srv: *Server, a: Allocator, request: *http.Server.Request, code: []const u8) void {
    const now = nowSeconds(srv.io);
    srv.pair_mu.lockUncancelable(srv.io);
    const ok = authz.PairCodes.redeem(&srv.pairs, code, now);
    srv.pair_mu.unlock(srv.io);
    if (!ok) return respondJson(request, 401, "{\"error\":{\"code\":\"unauthorized\",\"message\":\"pairing link expired or already used\"}}");
    // Each redemption gets its own nonce, so two devices that pair in the same
    // second hold different tokens and a revocation hits only one of them.
    var nonce: [authz.session_nonce_bytes]u8 = undefined;
    srv.io.random(&nonce);
    const token = authz.issueSessionToken(a, srv.secret, now, authz.session_ttl_s, &nonce) catch return;
    const name = deviceName(request);
    // Record the device so it can be listed and revoked later. Best effort: a
    // read-only data directory must not break pairing.
    _ = srv.devices.add(token, name) catch {};
    if (acceptsHtml(request)) {
        const cookie = std.fmt.allocPrint(a, "oi_session_{d}={s}; Path=/; HttpOnly; SameSite=Lax; Max-Age=34560000", .{ srv.port, token }) catch return;
        request.respond("", .{
            .status = @fromBackingInt(@intCast(302)),
            .keep_alive = false,
            .extra_headers = &.{
                .{ .name = "location", .value = "/" },
                .{ .name = "set-cookie", .value = cookie },
            },
        }) catch {};
        return;
    }
    // A native client gets the device name and the address list too, so it can
    // save alternates and race them later without a second call.
    var aw: Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    const urls = serverUrls(srv, a) catch &.{};
    w.print("{{\"token\":{f},\"device_name\":{f},\"urls\":[", .{
        json.fmtString(token), json.fmtString(name),
    }) catch return;
    for (urls, 0..) |u, i| w.print("{s}{f}", .{ if (i > 0) "," else "", json.fmtString(u) }) catch return;
    w.writeAll("]}") catch return;
    respondJson(request, 200, aw.written());
}

/// True when the request looks like a browser navigation.
fn acceptsHtml(request: *http.Server.Request) bool {
    var it = request.iterateHeaders();
    while (it.next()) |h| {
        if (!std.ascii.eqlIgnoreCase(h.name, "accept")) continue;
        return std.ascii.findIgnoreCase(h.value, "text/html") != null;
    }
    return false;
}

// ---- files and VCS -----------------------------------------------------------------

/// The directory a file or VCS call is scoped to: `?cwd=` when it resolves to an
/// absolute path, otherwise the daemon's working directory.
fn workspace(srv: *Server, a: Allocator, req: Req) []const u8 {
    const raw = urlDecode(a, queryParam(req.query, "cwd")) catch return srv.k.cfg.cwd;
    if (raw.len == 0) return srv.k.cfg.cwd;
    return absPath(srv, a, raw) catch srv.k.cfg.cwd;
}

fn apiErrorCode(e: anyerror) struct { code: []const u8, status: u16 } {
    const name = @errorName(e);
    const eq = std.mem.eql;
    if (eq(u8, name, "Outside") or eq(u8, name, "InvalidPath")) return .{ .code = "forbidden", .status = 403 };
    if (eq(u8, name, "FileNotFound") or eq(u8, name, "NotFound")) return .{ .code = "not_found", .status = 404 };
    if (eq(u8, name, "NotDir") or eq(u8, name, "NotADirectory")) return .{ .code = "not_a_directory", .status = 400 };
    if (eq(u8, name, "AccessDenied") or eq(u8, name, "PermissionDenied")) return .{ .code = "forbidden", .status = 403 };
    if (eq(u8, name, "TooLarge")) return .{ .code = "too_large", .status = 413 };
    if (eq(u8, name, "NoRepo")) return .{ .code = "not_a_repo", .status = 400 };
    if (eq(u8, name, "NoGit")) return .{ .code = "git_missing", .status = 500 };
    if (eq(u8, name, "NoBase")) return .{ .code = "no_base", .status = 409 };
    if (eq(u8, name, "AlreadyRepo")) return .{ .code = "already_a_repo", .status = 409 };
    if (eq(u8, name, "OutOfMemory")) return .{ .code = "internal", .status = 500 };
    return .{ .code = "failed", .status = 500 };
}

fn respondApiError(a: Allocator, request: *http.Server.Request, e: anyerror) void {
    const info = apiErrorCode(e);
    const body = std.fmt.allocPrint(a, "{{\"error\":{{\"code\":{f},\"message\":{f}}}}}", .{
        json.fmtString(info.code), json.fmtString(@errorName(e)),
    }) catch return;
    respondJson(request, info.status, body);
}

/// GET /v1/fs/list?path=&cwd=&files=1
fn apiFsList(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    const root = workspace(srv, a, req);
    const raw = urlDecode(a, queryParam(req.query, "path")) catch return respondJson(request, 400, api_bad_request);
    const target = if (raw.len == 0) root else api.fs.resolveWithin(a, srv.io, root, raw) catch |e| return respondApiError(a, request, e);
    listDirs(srv, a, request, target, std.mem.eql(u8, queryParam(req.query, "files"), "1"));
}

/// GET /v1/fs/find?query=&limit=&timeout_ms=&cwd=
fn apiFsFind(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    const root = workspace(srv, a, req);
    const query = urlDecode(a, queryParam(req.query, "query")) catch return respondJson(request, 400, api_bad_request);
    if (query.len == 0) return respondJson(request, 400, "{\"error\":{\"code\":\"bad_request\",\"message\":\"query is required\"}}");
    const max = std.math.clamp(std.fmt.parseInt(usize, queryParam(req.query, "limit"), 10) catch 100, 1, api.fs.max_find);
    const deadline = std.math.clamp(std.fmt.parseInt(u64, queryParam(req.query, "timeout_ms"), 10) catch 5000, 1, 30000);
    const body = api.fs.findJson(a, srv.io, root, query, max, deadline) catch |e| return respondApiError(a, request, e);
    respondJson(request, 200, body);
}

/// GET /v1/fs/read?path=[&after=] with an optional `Range: bytes=a-b` header.
fn apiFsRead(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    const root = workspace(srv, a, req);
    const raw = urlDecode(a, queryParam(req.query, "path")) catch return respondJson(request, 400, api_bad_request);
    if (raw.len == 0) return respondJson(request, 400, "{\"error\":{\"code\":\"bad_request\",\"message\":\"path is required\"}}");
    const path = api.fs.resolveWithin(a, srv.io, root, raw) catch |e| return respondApiError(a, request, e);

    var start: u64 = std.fmt.parseInt(u64, queryParam(req.query, "after"), 10) catch 0;
    var end: ?u64 = null;
    if (parseRange(req.range)) |r| {
        start = r.start;
        end = r.end;
    }
    const want: usize = if (end) |e| @intCast(@max(1, @min(e + 1 - start, api.fs.max_read))) else api.fs.max_read;

    const got = api.fs.readRange(a, srv.io, path, start, want) catch |e| return respondApiError(a, request, e);
    var buf: [128]u8 = undefined;
    const last = start + got.data.len;
    const len_text = std.fmt.bufPrint(&buf, "{d}", .{got.data.len}) catch return;
    var range_buf: [128]u8 = undefined;
    const range_text = if (got.data.len > 0)
        std.fmt.bufPrint(&range_buf, "bytes {d}-{d}/{d}", .{ start, last - 1, got.size }) catch ""
    else
        std.fmt.bufPrint(&range_buf, "bytes */{d}", .{got.size}) catch "";

    request.respond(got.data, .{
        .status = if (start > 0 or end != null) @fromBackingInt(@intCast(206)) else .ok,
        .keep_alive = false,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "application/octet-stream" },
            .{ .name = "content-length", .value = len_text },
            .{ .name = "accept-ranges", .value = "bytes" },
            .{ .name = "content-range", .value = range_text },
        },
    }) catch {};
}

const ByteRange = struct { start: u64, end: ?u64 };

/// Parses `bytes=start-end`. Returns null for any other unit or a malformed
/// header, so the caller serves the whole file instead of guessing.
fn parseRange(raw: []const u8) ?ByteRange {
    if (raw.len < 7) return null;
    if (!std.ascii.eqlIgnoreCase(raw[0..6], "bytes=")) return null;
    const spec = std.mem.trim(u8, raw[6..], " \t");
    const dash = std.mem.findScalar(u8, spec, '-') orelse return null;
    const left = std.mem.trim(u8, spec[0..dash], " \t");
    const right = std.mem.trim(u8, spec[dash + 1 ..], " \t");
    if (left.len == 0) return null; // suffix ranges are not needed by the client
    const start = std.fmt.parseInt(u64, left, 10) catch return null;
    const end: ?u64 = if (right.len == 0) null else std.fmt.parseInt(u64, right, 10) catch return null;
    if (end) |e| if (e < start) return null;
    return .{ .start = start, .end = end };
}

/// PUT-style write behind POST: the body is the file content. The target may
/// not exist yet, so its directory is resolved inside the root and the final
/// name is appended, never resolved through a symlink or `..`.
fn apiFsWrite(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    const root = workspace(srv, a, req);
    const raw = urlDecode(a, queryParam(req.query, "path")) catch return respondJson(request, 400, api_bad_request);
    if (raw.len == 0) return respondJson(request, 400, "{\"error\":{\"code\":\"bad_request\",\"message\":\"path is required\"}}");

    const base = std.fs.path.basename(raw);
    if (base.len == 0 or std.mem.eql(u8, base, ".") or std.mem.eql(u8, base, "..")) {
        return respondJson(request, 400, "{\"error\":{\"code\":\"bad_request\",\"message\":\"path must name a file\"}}");
    }
    const parent_raw = std.fs.path.dirname(raw) orelse "";
    const parent = if (parent_raw.len == 0)
        root
    else
        api.fs.resolveWithin(a, srv.io, root, parent_raw) catch |e| return respondApiError(a, request, e);
    const path = std.fs.path.join(a, &.{ parent, base }) catch return;

    const n = api.fs.writeAt(a, srv.io, path, req.body) catch |e| return respondApiError(a, request, e);
    const body = std.fmt.allocPrint(a, "{{\"path\":{f},\"bytes\":{d}}}", .{ json.fmtString(path), n }) catch return;
    respondJson(request, 200, body);
}

/// GET /v1/branch?path=: the checked-out branch for a directory, for a header.
fn apiBranch(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    const raw = urlDecode(a, queryParam(req.query, "path")) catch "";
    const cwd = if (raw.len > 0) absPath(srv, a, raw) catch srv.k.cfg.cwd else srv.k.cfg.cwd;
    const branch = vcs.branchName(a, srv.io, cwd) orelse return respondJson(request, 404, api_not_found);
    var aw: Io.Writer.Allocating = .init(a);
    aw.writer.print("{{\"branch\":{f}}}", .{json.fmtString(branch)}) catch return;
    respondJson(request, 200, aw.written());
}

fn apiVcsStatus(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    const cwd = workspace(srv, a, req);
    const body = api.vcs.statusJson(a, srv.io, cwd) catch |e| return respondApiError(a, request, e);
    respondJson(request, 200, body);
}

fn apiVcsDiff(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    const cwd = workspace(srv, a, req);
    const mode: api.vcs.Mode = if (std.mem.eql(u8, queryParam(req.query, "mode"), "staged"))
        .staged
    else if (std.mem.eql(u8, queryParam(req.query, "mode"), "branch"))
        .branch
    else
        .working;
    const context = std.math.clamp(std.fmt.parseInt(u8, queryParam(req.query, "context"), 10) catch 3, 0, 10);
    const base = urlDecode(a, queryParam(req.query, "base")) catch "";
    const patch = api.vcs.diff(a, srv.io, cwd, mode, base, context) catch |e| return respondApiError(a, request, e);
    request.respond(patch, .{
        .status = .ok,
        .keep_alive = false,
        .extra_headers = &.{.{ .name = "content-type", .value = "text/x-patch; charset=utf-8" }},
    }) catch {};
}

fn apiVcsBranches(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    const cwd = workspace(srv, a, req);
    const body = api.vcs.branchesJson(a, srv.io, cwd) catch |e| return respondApiError(a, request, e);
    respondJson(request, 200, body);
}

fn apiVcsInit(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    const cwd = workspace(srv, a, req);
    api.vcs.init(a, srv.io, cwd) catch |e| return respondApiError(a, request, e);
    respondJson(request, 200, "{\"ok\":true}");
}

// ---- shell --------------------------------------------------------------------------

/// POST /v1/shell: run a command through the platform shell, output to a file.
fn apiShellStart(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    const sh = @import("api/shell.zig");
    const v = json.parseOrNull(a, req.body) orelse return respondJson(request, 400, api_bad_request);
    const cmd_text = json.str(v, "command");
    if (cmd_text.len == 0) {
        return respondJson(request, 400, "{\"error\":{\"code\":\"bad_request\",\"message\":\"command is required\"}}");
    }
    const cwd = workspace(srv, a, req);

    var id_raw: [8]u8 = undefined;
    srv.io.random(&id_raw);
    const id = std.fmt.allocPrint(a, "sh_{s}", .{std.fmt.bytesToHex(id_raw, .lower)}) catch return;
    const out_dir = util.join(a, &.{ srv.k.cfg.data_dir, "shell" }) catch return;
    const out_name = std.fmt.allocPrint(a, "{s}.log", .{id}) catch return;
    const out_path = util.join(a, &.{ out_dir, out_name }) catch return;

    // A shell command by definition goes through the platform shell.
    const argv: []const []const u8 = if (@import("builtin").os.tag == .windows)
        &.{ "cmd.exe", "/c", cmd_text }
    else
        &.{ "/bin/sh", "-c", cmd_text };

    const started = sh.start(a, srv.io, cwd, argv, out_path) catch |e| return respondApiError(a, request, e);

    srv.shell_mu.lockUncancelable(srv.io);
    if (srv.shells.count() >= sh.max_jobs) {
        var it = srv.shells.iterator();
        if (it.next()) |e| {
            srv.gpa.free(e.key_ptr.*);
            srv.gpa.free(e.value_ptr.out_path);
            srv.gpa.free(e.value_ptr.command);
            _ = srv.shells.swapRemove(e.key_ptr.*);
        }
    }
    // The map is keyed by the id this API returns, not the module's own id.
    const key = srv.gpa.dupe(u8, id) catch "";
    srv.shells.put(srv.gpa, key, .{
        .pid = started.pid,
        .out_path = srv.gpa.dupe(u8, started.out_path) catch "",
        .command = srv.gpa.dupe(u8, cmd_text) catch "",
    }) catch {};
    srv.shell_mu.unlock(srv.io);

    const body = std.fmt.allocPrint(a, "{{\"shell_id\":{f},\"pid\":{d},\"path\":{f}}}", .{
        json.fmtString(id), started.pid, json.fmtString(out_path),
    }) catch return;
    respondJson(request, 201, body);
}

fn shellJob(srv: *Server, id: []const u8, out: *ShellJob) bool {
    srv.shell_mu.lockUncancelable(srv.io);
    defer srv.shell_mu.unlock(srv.io);
    if (srv.shells.get(id)) |job| {
        out.* = job;
        return true;
    }
    return false;
}

/// GET /v1/shell: every job this daemon knows.
fn apiShellList(srv: *Server, a: Allocator, request: *http.Server.Request) void {
    const sh = @import("api/shell.zig");
    var aw: Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    w.writeAll("{\"shells\":[") catch return;
    var n: usize = 0;
    srv.shell_mu.lockUncancelable(srv.io);
    defer srv.shell_mu.unlock(srv.io);
    for (srv.shells.keys(), srv.shells.values()) |id, job| {
        if (n > 0) w.writeByte(',') catch return;
        const text: []const u8, const code: i32 = switch (sh.status(srv.io, job.pid)) {
            .running => .{ "running", 0 },
            .exited => |c| .{ "exited", c },
            .unknown => .{ "unknown", 0 },
        };
        w.print("{{\"shell_id\":{f},\"pid\":{d},\"status\":\"{s}\",\"exit\":{d},\"command\":{f}}}", .{
            json.fmtString(id), job.pid, text, code, json.fmtString(job.command),
        }) catch return;
        n += 1;
    }
    w.writeAll("]}") catch return;
    respondJson(request, 200, aw.written());
}

/// GET /v1/shell/{id}
fn apiShellStatus(srv: *Server, a: Allocator, request: *http.Server.Request, id: []const u8) void {
    const sh = @import("api/shell.zig");
    var job: ShellJob = undefined;
    if (!shellJob(srv, id, &job)) return respondJson(request, 404, api_not_found);
    const text: []const u8, const code: i32 = switch (sh.status(srv.io, job.pid)) {
        .running => .{ "running", 0 },
        .exited => |c| .{ "exited", c },
        .unknown => .{ "unknown", 0 },
    };
    const body = std.fmt.allocPrint(a, "{{\"shell_id\":{f},\"pid\":{d},\"status\":\"{s}\",\"exit\":{d},\"path\":{f}}}", .{
        json.fmtString(id), job.pid, text, code, json.fmtString(job.out_path),
    }) catch return;
    respondJson(request, 200, body);
}

/// GET /v1/shell/{id}/output?after=0&max=65536
fn apiShellOutput(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req, id: []const u8) void {
    const sh = @import("api/shell.zig");
    var job: ShellJob = undefined;
    if (!shellJob(srv, id, &job)) return respondJson(request, 404, api_not_found);
    const after = std.fmt.parseInt(u64, queryParam(req.query, "after"), 10) catch 0;
    const max = std.math.clamp(std.fmt.parseInt(usize, queryParam(req.query, "max"), 10) catch 64 * 1024, 1, sh.max_read);
    const page = sh.read(a, srv.io, job.out_path, after, max) catch |e| return respondApiError(a, request, e);
    var aw: Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    w.print("{{\"after\":{d},\"next\":{d},\"eof\":{},\"data\":{f}}}", .{
        after, page.next, page.eof, json.fmtString(page.data),
    }) catch return;
    respondJson(request, 200, aw.written());
}

/// A rule request (`POST`/`DELETE /v1/permissions/rules`).
const RuleReq = struct {
    effect: rules.Effect,
    name: []const u8,
    /// The rule as written (stored in the file).
    raw: []const u8,
    /// The rule the live set holds (path patterns made absolute).
    text: []const u8,
    project: bool,
    cwd: []const u8,
};

/// Parses `{effect, rule, scope?, cwd?}`. On a bad request it sets `why` and
/// returns null; the caller answers 400.
fn ruleRequest(srv: *Server, a: Allocator, v: json.Value, why: *[]const u8) ?RuleReq {
    const name = json.str(v, "effect");
    const effect: rules.Effect = if (std.mem.eql(u8, name, "allow")) .allow else if (std.mem.eql(u8, name, "ask")) .ask else if (std.mem.eql(u8, name, "deny")) .deny else {
        why.* = "effect must be allow, ask or deny";
        return null;
    };
    const raw = util.trimSpace(json.str(v, "rule"));
    if (raw.len == 0) {
        why.* = "rule is required, like bash(git status *)";
        return null;
    }
    const scope = json.str(v, "scope");
    const want_project = blk: {
        if (std.mem.eql(u8, scope, "project")) break :blk true;
        if (std.mem.eql(u8, scope, "user")) break :blk false;
        // no scope: a cwd makes it this project's rule
        break :blk json.str(v, "cwd").len > 0;
    };
    var cwd: []const u8 = "";
    if (want_project) {
        cwd = projectPath(srv, a, json.str(v, "cwd")) catch |e| {
            why.* = switch (e) {
                error.NotAbsolute => "cwd is required and must be absolute for a project rule",
                error.NotADirectory => "cwd is not a directory",
                error.OutOfMemory => "out of memory",
            };
            return null;
        };
    }
    const text = if (want_project) (rules.absolutize(a, raw, cwd) catch {
        why.* = "out of memory";
        return null;
    }) else raw;
    _ = rules.parse(effect, text) catch {
        why.* = "invalid rule (use tool or tool(pattern))";
        return null;
    };
    return .{ .effect = effect, .name = name, .raw = raw, .text = text, .project = want_project, .cwd = cwd };
}

/// The User-Agent's first product, cut to 40 characters, as the device name a
/// pairing records.
fn deviceName(request: *http.Server.Request) []const u8 {
    var it = request.iterateHeaders();
    while (it.next()) |h| {
        if (!std.ascii.eqlIgnoreCase(h.name, "user-agent")) continue;
        const raw = std.mem.trim(u8, h.value, " \t");
        if (raw.len == 0) break;
        return util.firstLine(raw, 40);
    }
    return "device";
}
/// GET /v1/tokens: paired devices, with the revocation time (0 while valid).
fn apiTokens(srv: *Server, a: Allocator, request: *http.Server.Request) void {
    var b: std.ArrayList(u8) = .empty;
    srv.devices.mu.lockUncancelable(srv.io);
    defer srv.devices.mu.unlock(srv.io);
    b.appendSlice(a, "{\"tokens\":[") catch return;
    var n: usize = 0;
    for (srv.devices.list.items) |e| {
        if (n > 0) b.append(a, ',') catch return;
        b.print(a, "{{\"id\":{f},\"name\":{f},\"created_ns\":{d},\"revoked_ns\":{d}}}", .{
            json.fmtString(e.id), json.fmtString(e.name), e.created_ns, e.revoked_ns,
        }) catch return;
        n += 1;
    }
    b.appendSlice(a, "]}") catch return;
    respondJson(request, 200, b.items);
}

/// DELETE /v1/tokens/{id}: revoke one paired device. The server secret keeps
/// working; only tokens issued by pairing can be revoked.
fn apiTokenRevoke(srv: *Server, request: *http.Server.Request, id: []const u8) void {
    if (!srv.devices.revoke(id)) return respondJson(request, 404, "{\"error\":{\"code\":\"not_found\",\"message\":\"no such token, or already revoked\"}}");
    respondJson(request, 200, "{\"ok\":true}");
}

/// GET /v1/sessions/{id}/inbox: prompts waiting for a turn boundary.
fn apiInboxList(srv: *Server, st: *Store, a: Allocator, request: *http.Server.Request, sid: []const u8) anyerror!void {
    _ = srv;
    var aw: Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    const rows = try inbox.list(st.db, a, sid);
    w.writeAll("{\"inbox\":[") catch return;
    for (rows, 0..) |item, n| {
        const v = json.parseOrNull(a, item.body) orelse json.emptyObject();
        if (n > 0) w.writeByte(',') catch return;
        w.print("{{\"prompt_id\":{f},\"text\":{f},\"model\":{f},\"effort\":{f},\"delivery\":{f}}}", .{
            json.fmtString(item.id),              json.fmtString(json.str(v, "text")),
            json.fmtString(json.str(v, "model")), json.fmtString(json.str(v, "effort")),
            json.fmtString(item.delivery),
        }) catch return;
    }
    w.writeAll("]}") catch return;
    respondJson(request, 200, aw.written());
}

/// DELETE /v1/sessions/{id}/inbox/{prompt_id}
fn apiInboxCancel(srv: *Server, _: Allocator, request: *http.Server.Request, sid: []const u8, qid: []const u8) void {
    var msg: [256]u8 = @splat(0);
    var st = Store.open(srv.io, srv.k.cfg.db_path, &msg) catch return respondJson(request, 500, api_store_error);
    defer st.close();
    if (!(inbox.cancel(st.db, sid, qid) catch false)) return respondJson(request, 404, api_not_found);
    srv.notifyInbox(sid, "{\"op\":\"cancelled\"}");
    respondJson(request, 200, "{\"ok\":true}");
}

/// PATCH /v1/sessions/{id}/inbox/{prompt_id}: sets a pending prompt's delivery
/// (`{"delivery":"steer" | "queue"}`). Moved to the main thread, since steering
/// an idle session wakes a turn and a running one is read at its next step.
fn apiInboxPatch(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req, sid: []const u8, qid: []const u8, ok_status: u16) void {
    var v = json.parseOrNull(a, req.body) orelse json.emptyObject();
    json.put(a, &v, "id", .{ .string = qid }) catch return respondJson(request, 500, api_store_error);
    const arg = json.stringify(a, v) catch return respondJson(request, 500, api_store_error);
    command(srv, request, .{ .kind = .inbox_patch, .sid = sid, .arg = arg }, ok_status);
}

/// GET /v1/fs/watch?path=&cwd=: streams changes to one file as SSE.
fn apiFsWatch(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    const root = workspace(srv, a, req);
    const raw = urlDecode(a, queryParam(req.query, "path")) catch return respondJson(request, 400, api_bad_request);
    if (raw.len == 0) return respondJson(request, 400, "{\"error\":{\"code\":\"bad_request\",\"message\":\"path is required\"}}");
    const path = api.fs.resolveWithin(a, srv.io, root, raw) catch |e| return respondApiError(a, request, e);

    var bw = request.respondStreaming(&.{}, .{ .respond_options = .{
        .transfer_encoding = .none,
        .keep_alive = false,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "text/event-stream" },
            .{ .name = "cache-control", .value = "no-cache, no-transform" },
            .{ .name = "x-accel-buffering", .value = "no" },
        },
    } }) catch return;

    const io = srv.io;
    var last_ns: i128 = -1;
    var last_size: u64 = 0;
    var last_beat = util.monoMs(io);
    bw.writer.print("data: {{\"type\":\"watch.ready\",\"path\":{f}}}\n\n", .{json.fmtString(path)}) catch return;
    bw.flush() catch return;

    while (true) {
        var st: Io.File.Stat = undefined;
        const stat_ok = blk: {
            st = Io.Dir.cwd().statFile(io, path, .{}) catch break :blk false;
            break :blk true;
        };
        const mtime: i128 = if (stat_ok) st.mtime.toNanoseconds() else -1;
        const size: u64 = if (stat_ok) st.size else 0;
        if (mtime != last_ns or size != last_size) {
            if (last_ns != -1) {
                bw.writer.print("data: {{\"type\":\"fs.changed\",\"path\":{f},\"at_ns\":{d},\"size\":{d},\"exists\":{}}}\n\n", .{
                    json.fmtString(path), util.nowNs(io), size, stat_ok,
                }) catch return;
                bw.flush() catch return;
                last_beat = util.monoMs(io);
            }
            last_ns = mtime;
            last_size = size;
        } else if (util.monoMs(io) - last_beat >= 15_000) {
            bw.writer.writeAll(":hb\n\n") catch return;
            bw.flush() catch return;
            last_beat = util.monoMs(io);
        }
        Io.sleep(io, .fromMilliseconds(1000), .awake) catch return;
    }
}

/// DELETE /v1/shell/{id}
fn apiShellKill(srv: *Server, a: Allocator, request: *http.Server.Request, id: []const u8) void {
    const sh = @import("api/shell.zig");
    var job: ShellJob = undefined;
    if (!shellJob(srv, id, &job)) return respondJson(request, 404, api_not_found);
    sh.kill(srv.io, job.pid) catch |e| return respondApiError(a, request, e);
    respondJson(request, 200, "{\"ok\":true}");
}

// ---- worktrees ------------------------------------------------------------------------

/// GET /v1/worktrees?cwd=
fn apiWorktreeList(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    const repo = workspace(srv, a, req);
    const body = api.worktree.listJson(a, srv.io, repo) catch |e| return respondApiError(a, request, e);
    respondJson(request, 200, body);
}

/// POST /v1/worktrees {path, branch, create_branch}
fn apiWorktreeAdd(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    const repo = workspace(srv, a, req);
    const v = json.parseOrNull(a, req.body) orelse return respondJson(request, 400, api_bad_request);
    const path = json.str(v, "path");
    const branch = json.str(v, "branch");
    if (path.len == 0 or branch.len == 0) {
        return respondJson(request, 400, "{\"error\":{\"code\":\"bad_request\",\"message\":\"path and branch are required\"}}");
    }
    const body = api.worktree.add(a, srv.io, repo, path, branch, json.boolean(v, "create_branch")) catch |e| return respondApiError(a, request, e);
    respondJson(request, 201, body);
}

/// DELETE /v1/worktrees {path, force}
fn apiWorktreeRemove(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    const repo = workspace(srv, a, req);
    const v = json.parseOrNull(a, req.body) orelse return respondJson(request, 400, api_bad_request);
    const path = json.str(v, "path");
    if (path.len == 0) {
        return respondJson(request, 400, "{\"error\":{\"code\":\"bad_request\",\"message\":\"path is required\"}}");
    }
    api.worktree.remove(a, srv.io, repo, path, json.boolean(v, "force")) catch |e| return respondApiError(a, request, e);
    respondJson(request, 200, "{\"ok\":true}");
}


fn webPage(a: Allocator, request: *http.Server.Request, req: Req) void {
    const gzipped = build_options.web_ui_gzip;
    var body: []const u8 = web_page;
    var gzip = false;
    if (gzipped) {
        if (std.ascii.findIgnoreCase(req.accept_encoding, "gzip") != null) {
            gzip = true;
        } else {
            // a client without gzip (plain curl): inflate it here
            var in: Io.Reader = .fixed(web_page);
            const window = a.alloc(u8, std.compress.flate.max_window_len) catch return;
            var d: std.compress.flate.Decompress = .init(&in, .gzip, window);
            body = d.reader.allocRemaining(a, .unlimited) catch return respond(request, 500, "text/plain", "cannot inflate the web UI");
        }
    }
    const headers = [_]http.Header{
        .{ .name = "content-type", .value = "text/html; charset=utf-8" },
        .{ .name = "cache-control", .value = "no-cache" },
        .{ .name = "x-content-type-options", .value = "nosniff" },
        .{ .name = "referrer-policy", .value = "no-referrer" },
        // the page can approve commands: never inside another site's frame
        .{ .name = "x-frame-options", .value = "DENY" },
        .{ .name = "content-security-policy", .value = "frame-ancestors 'none'; base-uri 'none'; form-action 'self'; object-src 'none'" },
        .{ .name = "content-encoding", .value = "gzip" },
    };
    request.respond(body, .{
        .keep_alive = false,
        .extra_headers = if (gzip) &headers else headers[0 .. headers.len - 1],
    }) catch {};
}

/// Runs `cmd` on the main thread and sends its result; a 200 becomes `ok_status`.
fn command(srv: *Server, request: *http.Server.Request, cmd_in: Cmd, ok_status: u16) void {
    var cmd = cmd_in;
    submit(srv, &cmd);
    defer srv.gpa.free(cmd.result);
    respondJson(request, if (cmd.steered) 200 else if (cmd.status == 200) ok_status else cmd.status, cmd.result);
}

const ReadRoute = fn (srv: *Server, s: *Store, a: Allocator, request: *http.Server.Request, sid: []const u8) anyerror!void;

/// Runs a read-only route on its own lightweight read-only SQLite connection.
fn withStore(srv: *Server, a: Allocator, request: *http.Server.Request, sid: []const u8, comptime f: ReadRoute) void {
    var msg: [256]u8 = @splat(0);
    var s = Store.openReadOnly(srv.io, srv.k.cfg.db_path, &msg) catch {
        const body = std.fmt.allocPrint(a, "{{\"error\":{f}}}", .{json.fmtString(std.mem.sliceTo(&msg, 0))}) catch return;
        return respondJson(request, 500, body);
    };
    defer s.close();
    f(srv, &s, a, request, sid) catch |e| {
        const body = std.fmt.allocPrint(a, "{{\"error\":{f}}}", .{json.fmtString(@errorName(e))}) catch return;
        respondJson(request, 500, body);
    };
}

/// GET /session[?cwd=dir][&limit=n]: root sessions, newest first.
fn listSessions(srv: *Server, s: *Store, a: Allocator, request: *http.Server.Request, query: []const u8) !void {
    const limit = std.math.clamp(std.fmt.parseInt(usize, queryParam(query, "limit"), 10) catch 100, 1, 2000);
    const cwd = try urlDecode(a, queryParam(query, "cwd"));
    const list = if (cwd.len > 0) try s.listSessionsIn(a, cwd, limit) else try s.listSessions(a, limit);
    var aw: Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    try w.writeAll("{\"sessions\":[");
    for (list, 0..) |info, i| {
        if (i > 0) try w.writeByte(',');
        try w.print("{{\"id\":{f},\"title\":{f},\"cwd\":{f},\"head\":{f},\"events\":{d},\"created_ns\":{d},\"running\":{}}}", .{
            json.fmtString(info.id), json.fmtString(info.title), json.fmtString(info.cwd), json.fmtString(info.head), info.n_events, info.created_ns, srv.isBusy(info.id),
        });
    }
    try w.writeAll("]}");
    respondJson(request, 200, aw.written());
}

/// GET /project: projects, most recently used first, and where a session
/// starts when no project is given.
fn listProjects(srv: *Server, s: *Store, a: Allocator, request: *http.Server.Request, _: []const u8) !void {
    var aw: Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    try w.print("{{\"default\":{f},\"home\":{f},\"projects\":[", .{ json.fmtString(srv.k.cfg.cwd), json.fmtString(util.homeDir(srv.k.env)) });
    for (try s.listProjects(a), 0..) |p, i| {
        if (i > 0) try w.writeByte(',');
        try w.print("{{\"path\":{f},\"name\":{f},\"sessions\":{d},\"last_ns\":{d}}}", .{
            json.fmtString(p.path), json.fmtString(std.fs.path.basename(p.path)), p.sessions, p.last_ns,
        });
    }
    try w.writeAll("]}");
    respondJson(request, 200, aw.written());
}

/// `~` expanded and `..` resolved; absolute paths only.
fn absPath(srv: *Server, a: Allocator, raw: []const u8) error{ NotAbsolute, OutOfMemory }![]const u8 {
    const p = std.mem.trim(u8, raw, " \t\r\n");
    const home = util.homeDir(srv.k.env);
    const full = if (std.mem.eql(u8, p, "~"))
        home
    else if (std.mem.startsWith(u8, p, "~/") or std.mem.startsWith(u8, p, "~\\"))
        try util.join(a, &.{ home, p[2..] })
    else
        p;
    if (full.len == 0 or !std.fs.path.isAbsolute(full)) return error.NotAbsolute;
    return std.fs.path.resolveAlloc(a, &.{full});
}

/// A project's directory: absolute, existing. (Removing takes any path.)
fn projectPath(srv: *Server, a: Allocator, raw: []const u8) error{ NotAbsolute, NotADirectory, OutOfMemory }![]const u8 {
    const p = try absPath(srv, a, raw);
    var d = Io.Dir.cwd().openDir(srv.io, p, .{}) catch return error.NotADirectory;
    d.close(srv.io);
    return p;
}

/// GET /fs?path=dir[&files=1]: the directories in `dir` (default: home),
/// and with files=1 its other entries too, for folder and file pickers.
fn listDirs(srv: *Server, a: Allocator, request: *http.Server.Request, raw: []const u8, with_files: bool) void {
    const io = srv.io;
    const path = absPath(srv, a, if (raw.len > 0) raw else "~") catch |e| return respondJson(request, 400, if (e == error.NotAbsolute) "{\"error\":\"path must be absolute (or start with ~)\"}" else "{\"error\":\"out of memory\"}");
    var dir = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |e| {
        const body = std.fmt.allocPrint(a, "{{\"error\":{f},\"path\":{f}}}", .{ json.fmtString(switch (e) {
            error.FileNotFound => "no such directory",
            error.NotDir => "not a directory",
            error.AccessDenied, error.PermissionDenied => "permission denied",
            else => @errorName(e),
        }), json.fmtString(path) }) catch return;
        return respondJson(request, 404, body);
    };
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var files: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        const is_dir = switch (entry.kind) {
            .directory => true,
            // a link to a directory counts
            .sym_link => blk: {
                var sub = dir.openDir(io, entry.name, .{}) catch break :blk false;
                sub.close(io);
                break :blk true;
            },
            else => false,
        };
        if (is_dir) {
            names.append(a, a.dupe(u8, entry.name) catch break) catch break;
        } else if (with_files) {
            files.append(a, a.dupe(u8, entry.name) catch break) catch break;
        }
        if (names.items.len + files.items.len >= 5000) break;
    }
    const order = struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            // visible first, then case-insensitive
            const hx = x.len > 0 and x[0] == '.';
            const hy = y.len > 0 and y[0] == '.';
            if (hx != hy) return hy;
            return std.ascii.lessThanIgnoreCase(x, y);
        }
    }.lt;
    std.mem.sort([]const u8, names.items, {}, order);
    std.mem.sort([]const u8, files.items, {}, order);
    var aw: Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    const parent = std.fs.path.dirname(path) orelse "";
    w.print("{{\"path\":{f},\"parent\":{f},\"home\":{f},\"sep\":{f},\"dirs\":[", .{
        json.fmtString(path), json.fmtString(parent), json.fmtString(util.homeDir(srv.k.env)), json.fmtString(std.fs.path.sep_str),
    }) catch return;
    for (names.items, 0..) |n, i| w.print("{s}{f}", .{ if (i > 0) "," else "", json.fmtString(n) }) catch return;
    w.writeAll("],\"files\":[") catch return;
    for (files.items, 0..) |n, i| w.print("{s}{f}", .{ if (i > 0) "," else "", json.fmtString(n) }) catch return;
    w.writeAll("]}") catch return;
    respondJson(request, 200, aw.written());
}

/// POST /upload?name=file: the body, saved under <data_dir>/uploads where
/// the agent can read it (`@path`), for clients on another device.
fn upload(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req) void {
    const name = uploadName(a, urlDecode(a, queryParam(req.query, "name")) catch return) catch return;
    var id: [8]u8 = undefined;
    srv.io.random(&id);
    const dir = util.join(a, &.{ srv.k.cfg.data_dir, "uploads", &std.fmt.bytesToHex(id, .lower) }) catch return;
    const path = util.join(a, &.{ dir, name }) catch return;
    writePrivate(srv.io, dir, path, req.body) catch |e| {
        const body = std.fmt.allocPrint(a, "{{\"error\":{f}}}", .{json.fmtString(@errorName(e))}) catch return;
        return respondJson(request, 500, body);
    };
    const body = std.fmt.allocPrint(a, "{{\"path\":{f},\"name\":{f},\"size\":{d}}}", .{ json.fmtString(path), json.fmtString(name), req.body.len }) catch return;
    respondJson(request, 201, body);
}

/// A file name safe to create: the last path segment, no control
/// characters, not empty or a dot name, at most 200 bytes.
fn uploadName(a: Allocator, raw: []const u8) Allocator.Error![]const u8 {
    var base = raw;
    if (std.mem.findLastAny(u8, base, "/\\")) |i| base = base[i + 1 ..];
    var out: std.ArrayList(u8) = .empty;
    for (base) |c| if (c >= 0x20 and c != 0x7f and c != ':') try out.append(a, c);
    var n = std.mem.trim(u8, out.items, " .");
    if (n.len == 0) n = "file";
    return n[0..@min(n.len, 200)];
}

test uploadName {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("passwd", try uploadName(a, "../../etc/passwd"));
    try std.testing.expectEqualStrings("file", try uploadName(a, ".."));
    try std.testing.expectEqualStrings("my notes.txt", try uploadName(a, "C:\\x\\my notes.txt"));
    try std.testing.expectEqualStrings("file", try uploadName(a, ""));
}

/// Percent-decodes a query value (`+` is a space).
fn urlDecode(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    if (std.mem.findAny(u8, s, "%+") == null) return s;
    var out: std.ArrayList(u8) = try .initCapacity(a, s.len);
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (c == '+') {
            out.appendAssumeCapacity(' ');
        } else if (c == '%' and i + 2 < s.len + 1 and i + 3 <= s.len) {
            if (std.fmt.parseInt(u8, s[i + 1 .. i + 3], 16)) |b| {
                out.appendAssumeCapacity(b);
                i += 2;
            } else |_| out.appendAssumeCapacity(c);
        } else out.appendAssumeCapacity(c);
    }
    return out.items;
}

test urlDecode {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const x = try urlDecode(arena.allocator(), "%2Fhome%2Fme+x%zz");
    try std.testing.expectEqualStrings("/home/me x%zz", x);
}

fn showSession(srv: *Server, s: *Store, a: Allocator, request: *http.Server.Request, sid: []const u8) !void {
    const info = (try s.getSession(a, sid)) orelse return respondJson(request, 404, "{\"error\":\"no such session\"}");
    var aw: Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    try w.print("{{\"id\":{f},\"title\":{f},\"cwd\":{f},\"head\":{f},\"running\":{},\"path\":[", .{
        json.fmtString(info.id), json.fmtString(info.title), json.fmtString(info.cwd), json.fmtString(info.head), srv.isBusy(info.id),
    });
    for (try s.path(a, info.head), 0..) |ev, i| {
        if (i > 0) try w.writeByte(',');
        try w.print("{{\"id\":{f},\"kind\":{f},\"ts_ns\":{d},\"tokens_in\":{d},\"tokens_out\":{d},\"tainted\":{},\"payload\":{s}}}", .{
            json.fmtString(ev.id), json.fmtString(ev.kind), ev.ts_ns, ev.tokens_in, ev.tokens_out, ev.tainted, ev.payload,
        });
    }
    try w.writeAll("]}");
    respondJson(request, 200, aw.written());
}

fn showTree(_: *Server, s: *Store, a: Allocator, request: *http.Server.Request, sid: []const u8) !void {
    var aw: Io.Writer.Allocating = .init(a);
    checkpoint.renderStoreTree(s, a, sid, &aw.writer) catch |e| switch (e) {
        error.NoSession => return respond(request, 404, "text/plain", "no such session"),
        else => |x| return x,
    };
    respond(request, 200, "text/plain; charset=utf-8", aw.written());
}

/// GET /permission: the open approval requests, oldest first.
fn listPermissions(srv: *Server, a: Allocator, request: *http.Server.Request) void {
    var b: std.ArrayList(u8) = .empty;
    b.appendSlice(a, "{\"permissions\":[") catch return;
    srv.perm_mu.lockUncancelable(srv.io);
    for (srv.perms.values(), 0..) |p, i| {
        if (i > 0) b.append(a, ',') catch break;
        b.appendSlice(a, p.update) catch break;
    }
    srv.perm_mu.unlock(srv.io);
    b.appendSlice(a, "]}") catch return;
    respondJson(request, 200, b.items);
}

// ---- SSE fan-out ------------------------------------------------------------------

/// One /events subscriber. The kernel sink (main thread) queues formatted
/// events; the connection job writes them out.
const Subscriber = struct {
    gpa: Allocator,
    io: Io,
    mu: Io.Mutex = .init,
    cond: Io.Condition = .init,
    queue: std.ArrayList([]u8) = .empty,
    /// Session id prefix ("" = every session).
    filter: []const u8,

    const max_queued_events = 1024;

    fn sink(sub: *Subscriber, u: Kernel.Update) void {
        // a session filter also matches its sub-agents' sessions
        if (sub.filter.len > 0 and u.session_id.len > 0 and !std.mem.startsWith(u8, u.session_id, sub.filter) and
            !(u.root_session_id.len > 0 and std.mem.startsWith(u8, u.root_session_id, sub.filter))) return;
        // Format the full SSE frame in a single allocation (avoids double-allocating per token).
        const msg = std.fmt.allocPrint(
            sub.gpa,
            "event: {s}\ndata: {{\"session_id\":{f},\"text\":{f},\"tool_id\":{f},\"tool_name\":{f},\"is_error\":{},\"parent_session_id\":{f},\"parent_tool_id\":{f},\"root_session_id\":{f},\"agent\":{f},\"depth\":{d},\"tokens_in\":{d},\"tokens_out\":{d},\"cost_usd\":{d},\"raw\":{f}}}\n\n",
            .{
                u.kind.name(),
                json.fmtString(u.session_id),        json.fmtString(u.text),           json.fmtString(u.tool_id),         json.fmtString(u.tool_name), u.is_error,
                json.fmtString(u.parent_session_id), json.fmtString(u.parent_tool_id), json.fmtString(u.root_session_id), json.fmtString(u.agent),     u.depth,
                u.tokens_in,                         u.tokens_out,                     u.cost_usd,                        json.fmtString(u.raw),
            },
        ) catch return;
        sub.mu.lockUncancelable(sub.io);
        if (sub.queue.items.len >= max_queued_events) {
            // Drop oldest event to keep slow/stalled SSE clients bounded in RAM.
            sub.gpa.free(sub.queue.orderedRemove(0));
        }
        sub.queue.append(sub.gpa, msg) catch sub.gpa.free(msg);
        sub.mu.unlock(sub.io);
        sub.cond.signal(sub.io);
    }
};

/// The data of an /events message (the Update schema).
fn updateJson(gpa: Allocator, u: Kernel.Update) Allocator.Error![]u8 {
    return std.fmt.allocPrint(gpa, "{{\"session_id\":{f},\"text\":{f},\"tool_id\":{f},\"tool_name\":{f},\"is_error\":{},\"parent_session_id\":{f},\"parent_tool_id\":{f},\"root_session_id\":{f},\"agent\":{f},\"depth\":{d},\"tokens_in\":{d},\"tokens_out\":{d},\"cost_usd\":{d},\"raw\":{f}}}", .{
        json.fmtString(u.session_id),        json.fmtString(u.text),           json.fmtString(u.tool_id),         json.fmtString(u.tool_name), u.is_error,
        json.fmtString(u.parent_session_id), json.fmtString(u.parent_tool_id), json.fmtString(u.root_session_id), json.fmtString(u.agent),     u.depth,
        u.tokens_in,                         u.tokens_out,                     u.cost_usd,                        json.fmtString(u.raw),
    });
}

fn events(srv: *Server, request: *http.Server.Request, filter: []const u8) void {
    const io = srv.io;
    var bw = request.respondStreaming(&.{}, .{ .respond_options = .{
        .transfer_encoding = .none,
        .keep_alive = false,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "text/event-stream" },
            .{ .name = "cache-control", .value = "no-cache" },
        },
    } }) catch return;
    bw.writer.writeAll(": oi event stream\n\n") catch return;
    bw.flush() catch return;

    var sub: Subscriber = .{ .gpa = srv.gpa, .io = io, .filter = filter };
    const id = srv.k.subscribe(.init(&sub, Subscriber.sink));
    defer {
        srv.k.unsubscribe(id);
        for (sub.queue.items) |m| srv.gpa.free(m);
        sub.queue.deinit(srv.gpa);
    }
    var batch: std.ArrayList([]u8) = .empty;
    defer batch.deinit(srv.gpa);
    const keepalive_ms: i64 = 15 * std.time.ms_per_s;
    var last = util.monoMs(io);
    while (true) {
        sub.mu.lockUncancelable(io);
        if (sub.queue.items.len == 0) {
            const elapsed = util.monoMs(io) - last;
            const wait_ms = @max(keepalive_ms - elapsed, 100);
            sub.cond.waitTimeout(io, &sub.mu, .{ .duration = .{ .raw = .fromMilliseconds(wait_ms), .clock = .awake } }) catch |e| switch (e) {
                error.Canceled => {
                    sub.mu.unlock(io);
                    return;
                },
                else => {},
            };
        }
        std.mem.swap(std.ArrayList([]u8), &batch, &sub.queue);
        sub.mu.unlock(io);
        var failed = false;
        for (batch.items) |m| {
            if (!failed) bw.writer.writeAll(m) catch {
                failed = true;
            };
            srv.gpa.free(m);
        }
        const n = batch.items.len;
        batch.clearRetainingCapacity();
        if (failed) return;
        if (n > 0) {
            bw.flush() catch return;
            last = util.monoMs(io);
        } else if (util.monoMs(io) - last >= keepalive_ms) {
            bw.writer.writeAll(": keepalive\n\n") catch return;
            bw.flush() catch return;
            last = util.monoMs(io);
        }
    }
}

// ---- /v1 event stream --------------------------------------------------------------

/// The v1 event name for a kernel delta. Deltas are ephemeral by definition:
/// their durable counterpart is a `message.created` frame from the log.
fn v1TypeName(kind: Kernel.Update.Kind) []const u8 {
    return switch (kind) {
        .text, .thinking => "part.delta",
        .tool_call => "tool.started",
        .tool_result => "tool.completed",
        .turn_start, .turn_end => "session.busy",
        .title => "session.updated",
        .inbox => "inbox.updated",
        .notice => "notice",
        .@"error" => "error",
        .agent_start, .agent_end, .agent_status => "subagent.activity",
    };
}

/// One v1 frame: `{"type","session_id","at_ns","ephemeral":true,"data":{...}}`.
/// Owned by `gpa`; the caller frees it or queues it.
fn v1Frame(gpa: Allocator, u: Kernel.Update, type_name: []const u8, at_ns: i64) ?[]u8 {
    const data = switch (u.kind) {
        .text => std.fmt.allocPrint(gpa, "{{\"message_id\":{f},\"part\":\"text\",\"text\":{f}}}", .{ json.fmtString(u.message_id), json.fmtString(u.text) }),
        .thinking => std.fmt.allocPrint(gpa, "{{\"message_id\":{f},\"part\":\"reasoning\",\"text\":{f}}}", .{ json.fmtString(u.message_id), json.fmtString(u.text) }),
        .tool_call => std.fmt.allocPrint(gpa, "{{\"tool_id\":{f},\"name\":{f},\"input\":{f}}}", .{ json.fmtString(u.tool_id), json.fmtString(u.tool_name), json.fmtString(u.raw) }),
        .tool_result => std.fmt.allocPrint(gpa, "{{\"tool_id\":{f},\"is_error\":{},\"output\":{f}}}", .{ json.fmtString(u.tool_id), u.is_error, json.fmtString(u.text) }),
        .turn_start => std.fmt.allocPrint(gpa, "{{\"busy\":true}}", .{}),
        .turn_end => std.fmt.allocPrint(gpa, "{{\"busy\":false,\"stop_reason\":{f},\"usage\":{{\"input\":{d},\"output\":{d},\"cost_usd\":{d}}}}}", .{ json.fmtString(u.text), u.tokens_in, u.tokens_out, u.cost_usd }),
        .title => std.fmt.allocPrint(gpa, "{{\"title\":{f}}}", .{json.fmtString(u.text)}),
        .inbox => std.fmt.allocPrint(gpa, "{{\"inbox\":{s}}}", .{if (u.raw.len > 0) u.raw else "{}"}),
        .notice, .@"error" => std.fmt.allocPrint(gpa, "{{\"text\":{f}}}", .{json.fmtString(u.text)}),
        .agent_start, .agent_end, .agent_status => std.fmt.allocPrint(gpa, "{{\"agent\":{f},\"text\":{f},\"parent_session_id\":{f},\"tool_id\":{f},\"depth\":{d}}}", .{
            json.fmtString(u.agent), json.fmtString(u.text), json.fmtString(u.parent_session_id), json.fmtString(u.tool_id), u.depth,
        }),
    } catch return null;
    defer gpa.free(data);
    return std.fmt.allocPrint(gpa, "data: {{\"type\":{f},\"session_id\":{f},\"at_ns\":{d},\"ephemeral\":true,\"data\":{s}}}\n\n", .{
        json.fmtString(type_name), json.fmtString(u.session_id), at_ns, data,
    }) catch null;
}

/// One /v1/events subscriber. Same bounded-queue discipline as the legacy
/// stream: a slow client loses its own connection, never a turn.
const V1Sub = struct {
    gpa: Allocator,
    io: Io,
    mu: Io.Mutex = .init,
    cond: Io.Condition = .init,
    queue: std.ArrayList([]u8) = .empty,
    filter: []const u8 = "",
    /// Comma-separated event types, "" for every type.
    types: []const u8 = "",
    /// Set when a turn ends: durable rows must be fetched and sent.
    catchup: bool = false,

    const max_queued_events = 1024;

    fn wants(self: *const V1Sub, type_name: []const u8) bool {
        if (self.types.len == 0) return true;
        var it = std.mem.splitScalar(u8, self.types, ',');
        while (it.next()) |t| {
            if (std.mem.eql(u8, std.mem.trim(u8, t, " \t"), type_name)) return true;
        }
        return false;
    }

    fn sink(self: *V1Sub, u: Kernel.Update) void {
        if (self.filter.len > 0 and u.session_id.len > 0 and !std.mem.startsWith(u8, u.session_id, self.filter) and
            !(u.root_session_id.len > 0 and std.mem.startsWith(u8, u.root_session_id, self.filter))) return;
        const type_name = v1TypeName(u.kind);
        if (!self.wants(type_name)) return;
        const msg = v1Frame(self.gpa, u, type_name, util.nowNs(self.io)) orelse return;
        self.mu.lockUncancelable(self.io);
        if (self.queue.items.len >= max_queued_events) self.gpa.free(self.queue.orderedRemove(0));
        self.queue.append(self.gpa, msg) catch self.gpa.free(msg);
        if (u.kind == .turn_end or u.kind == .agent_end) self.catchup = true;
        self.mu.unlock(self.io);
        self.cond.signal(self.io);
    }
};

/// Writes one durable log event as a v1 frame. Returns false when the event has
/// no v1 representation (bookkeeping rows), so the caller keeps its sequence.
fn writeDurable(w: *std.Io.Writer, a: Allocator, ev: Store.Event, seq: usize, types: []const u8) !bool {
    const eq = std.mem.eql;
    var type_name: []const u8 = "";
    var data: []const u8 = "";
    if (eq(u8, ev.kind, "user") or eq(u8, ev.kind, "steer") or eq(u8, ev.kind, "context")) {
        type_name = "message.created";
        const v = json.parseOrNull(a, ev.payload) orelse json.emptyObject();
        data = try std.fmt.allocPrint(a, "{{\"id\":\"msg_{s}\",\"role\":\"user\",\"text\":{f}}}", .{ ev.id, json.fmtString(json.str(v, "text")) });
    } else if (eq(u8, ev.kind, "assistant")) {
        type_name = "message.created";
        const v = json.parseOrNull(a, ev.payload) orelse json.emptyObject();
        data = try std.fmt.allocPrint(a, "{{\"id\":\"msg_{s}\",\"role\":\"assistant\",\"model\":{f},\"usage\":{{\"input\":{d},\"output\":{d}}}}}", .{
            ev.id, json.fmtString(json.str(v, "model")), ev.tokens_in, ev.tokens_out,
        });
    } else if (eq(u8, ev.kind, "tool_result")) {
        type_name = "tool.completed";
        const v = json.parseOrNull(a, ev.payload) orelse json.emptyObject();
        data = try std.fmt.allocPrint(a, "{{\"tool_id\":{f},\"is_error\":{},\"output\":{f}}}", .{
            json.fmtString(json.str(v, "tool_use_id")), json.boolean(v, "is_error"), json.fmtString(json.str(v, "content")),
        });
    } else if (eq(u8, ev.kind, "compaction")) {
        type_name = "compaction.completed";
        data = try std.fmt.allocPrint(a, "{{\"id\":\"msg_{s}\"}}", .{ev.id});
    } else if (eq(u8, ev.kind, "agent_report") or eq(u8, ev.kind, "agent_spawn")) {
        type_name = "subagent.activity";
        data = try std.fmt.allocPrint(a, "{{\"id\":\"{s}\"}}", .{ev.id});
    } else return false;

    if (types.len > 0) {
        var wanted = false;
        var it = std.mem.splitScalar(u8, types, ',');
        while (it.next()) |t| if (eq(u8, std.mem.trim(u8, t, " \t"), type_name)) {
            wanted = true;
        };
        if (!wanted) return false;
    }
    try w.print("data: {{\"id\":{f},\"seq\":{d},\"type\":{f},\"session_id\":{f},\"at_ns\":{d},\"data\":{s}}}\n\n", .{
        json.fmtString(ev.id), seq, json.fmtString(type_name), json.fmtString(ev.session_id), ev.ts_ns, data,
    });
    return true;
}

/// Reads the durable log for one session past `cursor`, writes each event as a
/// v1 frame, and advances the cursor. Used for the initial replay and again
/// after every turn, so a client that stays connected still receives the full
/// text rather than only the ephemeral deltas.
fn v1Catchup(srv: *Server, a: Allocator, w: *std.Io.Writer, session: []const u8, types: []const u8, cursor: *[]u8) !void {
    var msg: [256]u8 = @splat(0);
    const opened = Store.openReadOnly(srv.io, srv.k.cfg.db_path, &msg) catch return;
    var s = opened;
    defer s.close();

    const info = (s.getSession(a, session) catch return) orelse return;
    const path = s.path(a, info.head) catch return;

    var start: usize = 0;
    if (cursor.*.len > 0) {
        for (path, 0..) |ev, i| {
            if (std.mem.eql(u8, ev.id, cursor.*)) {
                start = i + 1;
                break;
            }
        }
    }
    var last_id: []const u8 = "";
    for (path[start..], start..) |ev, i| {
        if (writeDurable(w, a, ev, i, types) catch return) last_id = ev.id;
    }
    if (last_id.len > 0) {
        const copy = srv.gpa.dupe(u8, last_id) catch return;
        srv.gpa.free(cursor.*);
        cursor.* = copy;
    }
}

/// GET /v1/events?session=&after=&types=
///
/// Resumable by design: `after=<event id>` replays the durable log from that
/// point before switching to live deltas. Deltas are ephemeral; their durable
/// counterpart (a message.created frame) always follows, so a client that
/// reconnects mid-utterance still ends with the full text.
fn apiEvents(srv: *Server, request: *http.Server.Request, a: Allocator, query: []const u8) void {
    const io = srv.io;
    const session = urlDecode(a, queryParam(query, "session")) catch "";
    const after = urlDecode(a, queryParam(query, "after")) catch "";
    const types = urlDecode(a, queryParam(query, "types")) catch "";

    var bw = request.respondStreaming(&.{}, .{ .respond_options = .{
        .transfer_encoding = .none,
        .keep_alive = false,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "text/event-stream" },
            .{ .name = "cache-control", .value = "no-cache, no-transform" },
            .{ .name = "x-accel-buffering", .value = "no" },
            .{ .name = "x-content-type-options", .value = "nosniff" },
        },
    } }) catch return;

    var id_raw: [8]u8 = undefined;
    io.random(&id_raw);
    const stream_id = std.fmt.allocPrint(a, "{s}", .{std.fmt.bytesToHex(id_raw, .lower)}) catch return;
    bw.writer.print("data: {{\"type\":\"stream.ready\",\"stream_id\":{f},\"cursor\":{f}}}\n\n", .{
        json.fmtString(stream_id), json.fmtString(after),
    }) catch return;
    bw.flush() catch return;

    // Replay the durable log for this session, then follow live.
    var cursor: []u8 = srv.gpa.dupe(u8, if (session.len > 0) after else "") catch return;
    defer srv.gpa.free(cursor);
    if (session.len > 0) {
        v1Catchup(srv, a, &bw.writer, session, types, &cursor) catch {};
        bw.flush() catch return;
    }

    var sub: V1Sub = .{ .gpa = srv.gpa, .io = io, .filter = session, .types = types };
    const id = srv.k.subscribe(.init(&sub, V1Sub.sink));
    defer {
        srv.k.unsubscribe(id);
        for (sub.queue.items) |m| srv.gpa.free(m);
        sub.queue.deinit(srv.gpa);
    }

    var batch: std.ArrayList([]u8) = .empty;
    defer batch.deinit(srv.gpa);
    const keepalive_ms: i64 = 15 * std.time.ms_per_s;
    var last = util.monoMs(io);
    while (true) {
        sub.mu.lockUncancelable(io);
        if (sub.queue.items.len == 0) {
            const elapsed = util.monoMs(io) - last;
            const wait_ms = @max(keepalive_ms - elapsed, 100);
            sub.cond.waitTimeout(io, &sub.mu, .{ .duration = .{ .raw = .fromMilliseconds(wait_ms), .clock = .awake } }) catch |e| switch (e) {
                error.Canceled => {
                    sub.mu.unlock(io);
                    return;
                },
                else => {},
            };
        }
        std.mem.swap(std.ArrayList([]u8), &batch, &sub.queue);
        sub.mu.unlock(io);
        var failed = false;
        for (batch.items) |m| {
            if (!failed) bw.writer.writeAll(m) catch {
                failed = true;
            };
            srv.gpa.free(m);
        }
        const n = batch.items.len;
        batch.clearRetainingCapacity();
        if (failed) return;

        // A turn just ended: send the durable rows the deltas summarised.
        sub.mu.lockUncancelable(io);
        const wanted = sub.catchup;
        sub.catchup = false;
        sub.mu.unlock(io);
        if (wanted and session.len > 0) {
            v1Catchup(srv, a, &bw.writer, session, types, &cursor) catch return;
            bw.flush() catch return;
            last = util.monoMs(io);
        }
        if (n > 0) {
            bw.flush() catch return;
            last = util.monoMs(io);
        } else if (util.monoMs(io) - last >= keepalive_ms) {
            bw.writer.writeAll(":hb\n\n") catch return;
            bw.flush() catch return;
            last = util.monoMs(io);
        }
    }
}

/// Permission requests go out on the SSE stream as `permission` events
/// carrying a permission id; any authenticated client answers with
/// POST /permission/{id}. Other turns keep running meanwhile.
fn ask(srv: *Server, k: *Kernel, q: Kernel.Ask) void {
    var pid_buf: [16]u8 = undefined;
    const perm_id = std.fmt.bufPrint(&pid_buf, "p{d}", .{q.id}) catch unreachable;
    var text_buf: [1024]u8 = undefined;
    const label = if (q.label.len > 0) (std.fmt.allocPrint(srv.gpa, "[{s}] ", .{q.label}) catch "") else "";
    defer if (label.len > 0) srv.gpa.free(label);
    const text = std.fmt.bufPrint(&text_buf, "permission {s}: {s}{s} (POST /permission/{s} {{\"decision\":\"allow|always|reject\"}})", .{ perm_id, label, util.cutUtf8(q.summary, 800), perm_id }) catch q.summary;
    // details for clients that render approvals: the diff, the rules "always" saves
    var raw_arena: std.heap.ArenaAllocator = .init(srv.gpa);
    defer raw_arena.deinit();
    const ra = raw_arena.allocator();
    const raw = json.stringify(ra, json.object(ra, .{ .permission_id = perm_id, .command = q.command, .diff = q.diff, .rules = json.from(ra, q.rules) catch json.emptyArray(ra) }) catch json.emptyObject()) catch "";
    // a sub-agent's request belongs to the session the user is watching
    const root = if (k.scopeOf(q.session_id)) |sc| sc.root().sid else q.session_id;
    const u: Kernel.Update = .{ .kind = .notice, .session_id = q.session_id, .parent_session_id = q.parent_session_id, .root_session_id = root, .agent = q.agent, .tool_name = q.tool, .tool_id = perm_id, .text = text, .raw = raw };

    const key = srv.gpa.dupe(u8, perm_id) catch return k.answer(q.id, .no);
    const data = updateJson(srv.gpa, u) catch {
        srv.gpa.free(key);
        return k.answer(q.id, .no);
    };
    srv.perm_mu.lockUncancelable(srv.io);
    srv.perms.put(srv.gpa, key, .{ .ask = q.id, .update = data }) catch {
        srv.perm_mu.unlock(srv.io);
        srv.gpa.free(key);
        srv.gpa.free(data);
        return k.answer(q.id, .no);
    };
    srv.perm_mu.unlock(srv.io);
    k.emit(u);
}

/// The agent was cancelled before the client answered.
fn dismiss(srv: *Server, id: u32) void {
    var pid_buf: [16]u8 = undefined;
    const perm_id = std.fmt.bufPrint(&pid_buf, "p{d}", .{id}) catch return;
    srv.perm_mu.lockUncancelable(srv.io);
    const kv = srv.perms.fetchOrderedRemove(perm_id);
    srv.perm_mu.unlock(srv.io);
    if (kv) |e| {
        srv.gpa.free(e.key);
        srv.gpa.free(e.value.update);
    }
}

/// A `question` tool call goes out on the same stream as the permission ask,
/// as a `notice` whose tool is "question". The client answers with
/// POST /question/{id}; the turn waits meanwhile, and fails after the kernel's
/// question deadline if no client answers.
fn askQuestion(srv: *Server, k: *Kernel, q: Kernel.AskQuestion) void {
    var qid_buf: [16]u8 = undefined;
    const qid = std.fmt.bufPrint(&qid_buf, "q{d}", .{q.id}) catch unreachable;
    const first = if (q.questions.len > 0) q.questions[0] else Kernel.Question{ .header = "", .question = "", .options = &.{} };
    var text_buf: [1200]u8 = undefined;
    const text = std.fmt.bufPrint(&text_buf, "question {s}: {s} · {s}{s} (POST /question/{s} {{\"answers\":[[\"<label>\"]]}})", .{
        qid,
        first.header,
        util.cutUtf8(first.question, 600),
        if (q.questions.len > 1) " (+ more)" else "",
        qid,
    }) catch first.question;

    // the dialog needs every option: send the whole call, not a summary
    var raw_arena: std.heap.ArenaAllocator = .init(srv.gpa);
    defer raw_arena.deinit();
    const ra = raw_arena.allocator();
    const raw = blk: {
        var list = json.emptyArray(ra);
        for (q.questions) |item| {
            var opts = json.emptyArray(ra);
            for (item.options) |o| {
                const ov = json.object(ra, .{ .label = o.label, .description = o.description }) catch continue;
                json.push(&opts, ov) catch {};
            }
            const obj = json.object(ra, .{ .header = item.header, .question = item.question, .options = opts, .multiple = item.multiple }) catch continue;
            json.push(&list, obj) catch {};
        }
        const doc = json.object(ra, .{ .question_id = qid, .questions = list }) catch json.emptyObject();
        break :blk json.stringify(ra, doc) catch "";
    };
    // a sub-agent's question belongs to the session the user is watching
    const root = if (k.scopeOf(q.session_id)) |sc| sc.root().sid else q.session_id;
    const u: Kernel.Update = .{ .kind = .notice, .session_id = q.session_id, .parent_session_id = q.parent_session_id, .root_session_id = root, .agent = q.agent, .tool_name = "question", .tool_id = qid, .text = text, .raw = raw };

    const key = srv.gpa.dupe(u8, qid) catch return k.answerQuestion(q.id, "{\"dismiss\":true}");
    const data = updateJson(srv.gpa, u) catch {
        srv.gpa.free(key);
        return k.answerQuestion(q.id, "{\"dismiss\":true}");
    };
    srv.question_mu.lockUncancelable(srv.io);
    srv.questions.put(srv.gpa, key, .{ .ask = q.id, .update = data }) catch {
        srv.question_mu.unlock(srv.io);
        srv.gpa.free(key);
        srv.gpa.free(data);
        return k.answerQuestion(q.id, "{\"dismiss\":true}");
    };
    srv.question_mu.unlock(srv.io);
    k.emit(u);
}

/// The agent was cancelled, or the question expired, before the client
/// answered.
fn dismissQuestion(srv: *Server, id: u32) void {
    var qid_buf: [16]u8 = undefined;
    const qid = std.fmt.bufPrint(&qid_buf, "q{d}", .{id}) catch return;
    srv.question_mu.lockUncancelable(srv.io);
    const kv = srv.questions.fetchOrderedRemove(qid);
    srv.question_mu.unlock(srv.io);
    if (kv) |e| {
        srv.gpa.free(e.key);
        srv.gpa.free(e.value.update);
    }
}

/// Removes a waiting question and returns the kernel's id.
fn takeQuestion(srv: *Server, id: []const u8) ?u32 {
    srv.question_mu.lockUncancelable(srv.io);
    const kv = srv.questions.fetchOrderedRemove(id);
    srv.question_mu.unlock(srv.io);
    const e = kv orelse return null;
    srv.gpa.free(e.key);
    srv.gpa.free(e.value.update);
    return e.value.ask;
}

/// POST /question/{id}: {"answers":[["label"], ...]} or
/// {"dismiss":true} or {"dismiss":true,"message":"why"}.
fn answerQuestionRoute(srv: *Server, a: Allocator, request: *http.Server.Request, req: Req, id: []const u8) void {
    const v = json.parseOrNull(a, req.body) orelse json.emptyObject();
    if (!json.boolean(v, "dismiss") and json.arr(v, "answers").len == 0) {
        return respondJson(request, 400, "{\"error\":\"answers or dismiss:true is required\"}");
    }
    const ask_id = takeQuestion(srv, id) orelse return respondJson(request, 404, "{\"error\":\"no such question (answered, expired or cancelled)\"}");
    srv.k.answerQuestion(ask_id, req.body);
    respondJson(request, 200, "{\"ok\":true}");
}

/// GET /question: the open questions, oldest first.
fn listQuestions(srv: *Server, a: Allocator, request: *http.Server.Request) void {
    var b: std.ArrayList(u8) = .empty;
    b.appendSlice(a, "{\"questions\":[") catch return;
    srv.question_mu.lockUncancelable(srv.io);
    for (srv.questions.values(), 0..) |p, i| {
        if (i > 0) b.append(a, ',') catch break;
        b.appendSlice(a, p.update) catch break;
    }
    srv.question_mu.unlock(srv.io);
    b.appendSlice(a, "]}") catch return;
    respondJson(request, 200, b.items);
}

test isLoopbackHost {
    try std.testing.expect(isLoopbackHost("127.0.0.1:4096"));
    try std.testing.expect(isLoopbackHost("localhost"));
    try std.testing.expect(isLoopbackHost("[::1]:80"));
    try std.testing.expect(!isLoopbackHost("evil.example"));
    try std.testing.expect(!isLoopbackHost("localhost.evil.example:80"));
    try std.testing.expectEqualStrings("abc", queryParam("x=1&token=abc", "token"));
    try std.testing.expectEqualStrings("", queryParam("tokenx=1", "token"));
    try std.testing.expect(isWebRoute("/"));
    try std.testing.expect(isWebRoute("/s/abc"));
    try std.testing.expect(!isWebRoute("/session"));
    try std.testing.expect(!isWebRoute("/events"));
}

pub const openapi_spec =
    \\{
    \\  "openapi": "3.1.0",
    \\  "info": {"title": "oi agent harness", "version": "0.1.22", "description": "Local daemon driving the oi session engine. With a token (--token, OI_SERVE_TOKEN, or --host), all routes except /health require Authorization: Bearer <token>; GET /health says whether one is needed. Requests from other websites (Origin) are refused."},
    \\  "servers": [{"url": "http://127.0.0.1:4173"}],
    \\  "components": {
    \\    "securitySchemes": {"bearer": {"type": "http", "scheme": "bearer"}},
    \\    "schemas": {
    \\      "Session": {"type": "object", "properties": {"id": {"type": "string"}, "title": {"type": "string"}, "cwd": {"type": "string"}, "head": {"type": "string"}, "events": {"type": "integer"}, "created_ns": {"type": "integer"}, "running": {"type": "boolean", "description": "a turn is running"}}},
    \\      "Event": {"type": "object", "properties": {"id": {"type": "string"}, "kind": {"type": "string", "enum": ["user", "assistant", "tool_result", "inner_tool_call", "tools_activated", "compaction", "plugin_load", "plugin_reload", "steer", "agent_spawn", "agent_report"]}, "ts_ns": {"type": "integer"}, "tokens_in": {"type": "integer"}, "tokens_out": {"type": "integer"}, "tainted": {"type": "boolean"}, "payload": {"type": "object"}}},
    \\      "Child": {"type": "object", "description": "A sub-agent session started by this session", "properties": {"id": {"type": "string"}, "agent": {"type": "string"}, "title": {"type": "string"}, "state": {"type": "string", "enum": ["queued", "running", "done"]}, "events": {"type": "integer"}, "spawn_event": {"type": "string"}}},
    \\      "Update": {"type": "object", "description": "Data of every /events message", "properties": {"session_id": {"type": "string"}, "text": {"type": "string"}, "tool_id": {"type": "string"}, "tool_name": {"type": "string"}, "is_error": {"type": "boolean"}, "parent_session_id": {"type": "string", "description": "set for a sub-agent's session"}, "parent_tool_id": {"type": "string", "description": "the parent's agent tool call"}, "root_session_id": {"type": "string"}, "agent": {"type": "string"}, "depth": {"type": "integer"}, "tokens_in": {"type": "integer"}, "tokens_out": {"type": "integer"}, "cost_usd": {"type": "number"}, "raw": {"type": "string", "description": "JSON details: a tool_call's input; a permission notice's {permission_id, command, diff, rules}"}}},
    \\      "TurnResult": {"type": "object", "properties": {"session_id": {"type": "string"}, "model": {"type": "string"}, "stop_reason": {"type": "string"}, "steps": {"type": "integer"}, "tokens_in": {"type": "integer"}, "tokens_out": {"type": "integer"}, "cost_usd": {"type": "number"}, "error": {"type": ["string", "null"]}}},
    \\      "Error": {"type": "object", "properties": {"error": {"type": "string"}}}
    \\    }
    \\  },
    \\  "security": [{"bearer": []}],
    \\  "paths": {
    \\    "/health": {"get": {"security": [], "summary": "Liveness", "responses": {"200": {"description": "ok"}}}},
    \\    "/session": {
    \\      "get": {"summary": "List root sessions, newest first", "parameters": [{"name": "cwd", "in": "query", "schema": {"type": "string"}, "description": "only this project's"}, {"name": "limit", "in": "query", "schema": {"type": "integer", "default": 100, "maximum": 2000}}], "responses": {"200": {"description": "sessions", "content": {"application/json": {"schema": {"type": "object", "properties": {"sessions": {"type": "array", "items": {"$ref": "#/components/schemas/Session"}}}}}}}}},
    \\      "post": {"summary": "Create a session", "requestBody": {"content": {"application/json": {"schema": {"type": "object", "properties": {"cwd": {"type": "string"}}}}}}, "responses": {"201": {"description": "created", "content": {"application/json": {"schema": {"type": "object", "properties": {"id": {"type": "string"}}}}}}}}
    \\    },
    \\    "/session/{id}": {"get": {"summary": "Session with its current branch (root to head)", "parameters": [{"name": "id", "in": "path", "required": true, "schema": {"type": "string"}}], "responses": {"200": {"description": "session", "content": {"application/json": {"schema": {"allOf": [{"$ref": "#/components/schemas/Session"}, {"type": "object", "properties": {"path": {"type": "array", "items": {"$ref": "#/components/schemas/Event"}}}}]}}}}, "404": {"description": "not found"}}}},
    \\    "/session/{id}/tree": {"get": {"summary": "Event tree (text)", "parameters": [{"name": "id", "in": "path", "required": true, "schema": {"type": "string"}}], "responses": {"200": {"description": "tree", "content": {"text/plain": {}}}}}},
    \\    "/session/{id}/prompt": {"post": {"summary": "Start a turn (slash commands and @-mentions in the text are expanded). Returns 202 at once (deltas and turn_end stream on /events); with \"wait\": true it answers when the turn ends. Turns on different sessions run concurrently.", "parameters": [{"name": "id", "in": "path", "required": true, "schema": {"type": "string"}}], "requestBody": {"required": true, "content": {"application/json": {"schema": {"type": "object", "properties": {"text": {"type": "string"}, "model": {"type": "string", "description": "provider/model; defaults to the model the session last used"}, "effort": {"type": "string", "enum": ["none", "minimal", "low", "medium", "high", "xhigh", "max"], "description": "reasoning effort for this turn, clamped to what the model accepts; defaults to the configured one"}, "fast": {"type": "boolean", "description": "fast mode (faster output at premium pricing) where the model has it; defaults to the configured setting"}, "wait": {"type": "boolean", "default": false}, "delivery": {"type": "string", "enum": ["steer", "queue"], "description": "steer: wait in the inbox as a pending steer and join the running turn at its next step; queue: wait for the turn to end (default when busy)"}, "steer": {"type": "boolean", "default": false, "description": "older form of delivery=steer; answers 200 {steered:true, pending:true, prompt_id}, or 202 {queued:true, prompt_id} when that turn ended first"}, "images": {"type": "array", "description": "images sent with the text (PNG, JPEG, GIF, WebP; at most 5 MB each)", "items": {"type": "object", "required": ["media_type", "data"], "properties": {"media_type": {"type": "string"}, "data": {"type": "string", "description": "base64"}}}}, "files": {"type": "array", "description": "any files sent with the text (text, images, PDF, audio, or arbitrary binaries up to 32 MB each)", "items": {"type": "object", "required": ["data"], "properties": {"name": {"type": "string"}, "media_type": {"type": "string"}, "data": {"type": "string", "description": "base64"}}}}}}}}}, "responses": {"202": {"description": "turn started"}, "200": {"description": "turn finished (wait: true)", "content": {"application/json": {"schema": {"$ref": "#/components/schemas/TurnResult"}}}}, "400": {"description": "missing text, unknown model or invalid attachment"}, "409": {"description": "a turn is already running on this session"}}}},
    \\    "/session/{id}/cancel": {"post": {"summary": "Cancel this session's running turn and the sub-agents it waits on (background sub-agents keep running)", "parameters": [{"name": "id", "in": "path", "required": true, "schema": {"type": "string"}}], "responses": {"202": {"description": "cancelling"}, "409": {"description": "no turn is running"}}}},
    \\    "/session/{id}/children": {"get": {"summary": "The sub-agent sessions this session started", "parameters": [{"name": "id", "in": "path", "required": true, "schema": {"type": "string"}}], "responses": {"200": {"description": "children", "content": {"application/json": {"schema": {"type": "object", "properties": {"children": {"type": "array", "items": {"$ref": "#/components/schemas/Child"}}}}}}}}}},
    \\    "/session/{id}/rewind": {"post": {"summary": "Move the head to an earlier event and restore the files oi wrote since", "parameters": [{"name": "id", "in": "path", "required": true, "schema": {"type": "string"}}], "requestBody": {"content": {"application/json": {"schema": {"type": "object", "required": ["event_id"], "properties": {"event_id": {"type": "string"}, "files": {"type": "boolean", "default": true, "description": "also restore the workspace files"}, "force": {"type": "boolean", "default": false, "description": "overwrite files changed since oi wrote them"}}}}}}, "responses": {"200": {"description": "moved; lists restored, conflicting and failed files"}, "409": {"description": "the session is busy"}}}},
    \\    "/project": {"get": {"summary": "Projects: the directories sessions ran in plus added ones, most recently used first", "responses": {"200": {"description": "{default, home, projects: [{path, name, sessions, last_ns}]}"}}}, "post": {"summary": "Add a project (an existing directory; ~ is expanded)", "requestBody": {"content": {"application/json": {"schema": {"type": "object", "required": ["path"], "properties": {"path": {"type": "string"}}}}}}, "responses": {"201": {"description": "added"}, "400": {"description": "not an absolute path or not a directory"}}}, "delete": {"summary": "Remove a project from the list (its sessions are kept)", "requestBody": {"content": {"application/json": {"schema": {"type": "object", "required": ["path"], "properties": {"path": {"type": "string"}}}}}}, "responses": {"200": {"description": "removed"}}}},
    \\    "/upload": {"post": {"summary": "Save a file where the agent can read it (mention the returned path as @path)", "parameters": [{"name": "name", "in": "query", "schema": {"type": "string"}}], "requestBody": {"content": {"application/octet-stream": {}}}, "responses": {"201": {"description": "{path, name, size}"}, "413": {"description": "over 32 MB"}}}},
    \\    "/fs": {"get": {"summary": "A directory's subdirectories (and with files=1 its files), for folder and file pickers", "parameters": [{"name": "path", "in": "query", "schema": {"type": "string", "description": "absolute or ~; default ~"}}, {"name": "files", "in": "query", "schema": {"type": "string", "enum": ["1"]}}], "responses": {"200": {"description": "{path, parent, home, sep, dirs: [name], files: [name]}"}, "404": {"description": "missing or unreadable"}}}},
    \\    "/models": {"get": {"summary": "Models to pick from: those of providers with credentials, and the default", "responses": {"200": {"description": "{current, models: [{id, name, provider, connected}]}"}}}},
    \\    "/commands": {"get": {"summary": "Slash commands the agent expands: /compact, custom commands, skills", "responses": {"200": {"description": "{commands: [{name, description, argument_hint, source}]}"}}}},
    \\    "/session/{id}/checkpoint": {"get": {"summary": "Export a portable checkpoint (no credentials)", "parameters": [{"name": "id", "in": "path", "required": true, "schema": {"type": "string"}}], "responses": {"200": {"description": "checkpoint document"}}}},
    \\    "/checkpoint": {"post": {"summary": "Import a checkpoint", "requestBody": {"content": {"application/json": {}}}, "responses": {"201": {"description": "imported"}}}},
    \\    "/permission": {"get": {"summary": "Open permission requests (the data of their /events notices), for clients that connect after they were announced", "responses": {"200": {"description": "{permissions: [Update]}"}}}},
    \\    "/permission/{id}": {"post": {"summary": "Answer a permission request announced on /events", "parameters": [{"name": "id", "in": "path", "required": true, "schema": {"type": "string"}}], "requestBody": {"content": {"application/json": {"schema": {"type": "object", "properties": {"decision": {"type": "string", "enum": ["allow", "always", "reject"]}}}}}}, "responses": {"200": {"description": "recorded"}}}},
    \\    "/question": {"get": {"summary": "Open `question` tool calls (the data of their /events notices), for clients that connect after they were announced", "responses": {"200": {"description": "{questions: [Update]}"}}}},
    \\    "/question/{id}": {"post": {"summary": "Answer a question announced on /events: one string list per question, or dismiss it (a message with the dismissal is model-facing feedback)", "parameters": [{"name": "id", "in": "path", "required": true, "schema": {"type": "string"}}], "requestBody": {"content": {"application/json": {"schema": {"type": "object", "properties": {"answers": {"type": "array", "items": {"type": "array", "items": {"type": "string"}}, "description": "one list per question; [] = unanswered"}, "dismiss": {"type": "boolean", "description": "dismiss the questions instead of answering"}, "message": {"type": "string", "description": "with dismiss: feedback the model reads; without it, the dismissal ends the step"}}}}}}, "responses": {"200": {"description": "recorded"}, "404": {"description": "answered, expired or cancelled"}}}},
    \\    "/events": {"get": {"summary": "Server-Sent Events (data: Update): text, thinking, tool_call, tool_result, notice, error, turn_start, turn_end, agent_start, agent_end, agent_status, title. ?session= also matches that session's sub-agents.", "parameters": [{"name": "session", "in": "query", "schema": {"type": "string"}}], "responses": {"200": {"description": "event stream", "content": {"text/event-stream": {}}}}}},
    \\    "/openapi.json": {"get": {"summary": "This document", "responses": {"200": {"description": "OpenAPI 3.1"}}}}
    \\  }
    \\}
;
