//! `oi <command>` subcommands that need an open kernel.

const std = @import("std");
const oi = @import("oi");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Kernel = oi.Kernel;
const util = oi.util;
const qr = @import("qr.zig");
const provider_models = @import("provider_models.zig");

/// What a subcommand gets: the kernel, a process-lifetime arena, its
/// arguments, and the -s/--session flag.
pub const Ctx = struct {
    k: *Kernel,
    arena: Allocator,
    rest: []const []const u8,
    session: []const u8 = "",

    pub fn io(c: Ctx) Io {
        return c.k.io;
    }
};

/// Buffered stdout for command output.
pub const Stdout = struct {
    buf: [8192]u8 = undefined,
    fw: Io.File.Writer = undefined,

    pub fn init(s: *Stdout, io: Io) *Io.Writer {
        s.fw = Io.File.stdout().writer(io, &s.buf);
        return &s.fw.interface;
    }
};

/// `~/...` and relative paths made absolute, for commands that take a directory.
fn dirPath(c: Ctx, raw: []const u8) error{ NotAbsolute, OutOfMemory }![]const u8 {
    const t = util.trimSpace(raw);
    const home = util.homeDir(c.k.env);
    const full = if (std.mem.eql(u8, t, "~"))
        home
    else if (std.mem.startsWith(u8, t, "~/") or std.mem.startsWith(u8, t, "~\\"))
        try util.join(c.arena, &.{ home, t[2..] })
    else
        t;
    if (full.len == 0 or !std.fs.path.isAbsolute(full)) return error.NotAbsolute;
    return std.fs.path.resolveAlloc(c.arena, &.{full});
}

/// `oi fork [session] [--at event] [--title text]`: copy the branch up to an
/// event (default: the head) into a new session and print its id.
pub fn fork(c: Ctx) !u8 {
    const eql = std.mem.eql;
    var arg: []const u8 = "";
    var at: []const u8 = "";
    var title: []const u8 = "";
    var i: usize = 0;
    while (i < c.rest.len) : (i += 1) {
        const a = c.rest[i];
        if ((eql(u8, a, "--at") or eql(u8, a, "-e")) and i + 1 < c.rest.len) {
            i += 1;
            at = c.rest[i];
        } else if ((eql(u8, a, "--title") or eql(u8, a, "-t")) and i + 1 < c.rest.len) {
            i += 1;
            title = c.rest[i];
        } else {
            arg = a;
        }
    }
    if (arg.len == 0) arg = c.session;
    const sid = (try resolveSession(c, arg)) orelse return err("usage: oi fork [session] [--at event] [--title text]", .{});
    const head = (try c.k.store.getSessionHead(c.arena, sid)) orelse return err("no such session {s}", .{sid});
    const event_id = if (at.len > 0) at else head.head;
    const new_sid = c.k.store.forkSession(c.arena, sid, event_id, title) catch |e| switch (e) {
        error.NotFound => return err("no event {s} in {s}", .{ event_id, sid }),
        else => return err("fork failed: {s}", .{@errorName(e)}),
    };
    std.debug.print("forked {s} at {s} → {s}\n", .{ sid, oi.checkpoint.shortId(event_id), new_sid });
    return 0;
}

/// `oi move <dir> [-s session]`: repoint a session and the children that shared
/// its directory.
pub fn move(c: Ctx) !u8 {
    const raw = if (c.rest.len > 0) c.rest[0] else "";
    if (raw.len == 0) return err("usage: oi move <dir> [-s session]", .{});
    const dir = dirPath(c, raw) catch return err("dir must be absolute (or start with ~)", .{});
    var d = Io.Dir.cwd().openDir(c.io(), dir, .{}) catch return err("not a directory: {s}", .{dir});
    d.close(c.io());
    const sid = (try resolveSession(c, c.session)) orelse return err("no session to move (pass -s <id>)", .{});
    if (c.k.scopeOf(sid) != null) return err("the session is busy; wait for the turn to end", .{});
    const n = c.k.store.moveSession(c.arena, sid, dir) catch |e| return err("move failed: {s}", .{@errorName(e)});
    if (n == 0) return err("no such session {s}", .{sid});
    std.debug.print("moved {d} session{s} to {s}\n", .{ n, if (n == 1) "" else "s", dir });
    return 0;
}

/// `oi rules` lists the rules the kernel loaded; `add`/`remove` edit the file
/// that owns them and the live set, the same way the HTTP API does.
pub fn rules(c: Ctx) !u8 {
    const eql = std.mem.eql;
    var so: Stdout = .{};
    const w = so.init(c.io());
    const sub = if (c.rest.len > 0) c.rest[0] else "list";
    if (eql(u8, sub, "list") or eql(u8, sub, "ls")) {
        const items = c.k.cfg.permissions.rules.items;
        if (items.len == 0) {
            try w.writeAll("no permission rules (add one with oi rules add <allow|ask|deny> <rule>)\n");
            try w.flush();
            return 0;
        }
        for (items) |r| try w.print("{s: <5} {s}{s}\n", .{
            @tagName(r.effect),
            r.text,
            if (r.trusted) "" else "  (from a repository's config: cannot approve)",
        });
        try w.flush();
        return 0;
    }
    if (!eql(u8, sub, "add") and !eql(u8, sub, "remove")) return err("usage: oi rules [list | add|remove <allow|ask|deny> <rule> [--project <dir>]]", .{});
    if (c.rest.len < 3) return err("usage: oi rules {s} <allow|ask|deny> <rule> [--project <dir>]", .{sub});
    const effect_name = c.rest[1];
    const effect: oi.rules.Effect = if (eql(u8, effect_name, "allow"))
        .allow
    else if (eql(u8, effect_name, "ask"))
        .ask
    else if (eql(u8, effect_name, "deny"))
        .deny
    else
        return err("effect must be allow, ask or deny", .{});

    // The rule itself may contain spaces (bash(git status *)); --project names
    // a directory, everything else is the rule.
    var words: std.ArrayList([]const u8) = .empty;
    var project: []const u8 = "";
    var i: usize = 2;
    while (i < c.rest.len) : (i += 1) {
        if (eql(u8, c.rest[i], "--project") and i + 1 < c.rest.len) {
            i += 1;
            project = c.rest[i];
            continue;
        }
        try words.append(c.arena, c.rest[i]);
    }
    if (words.items.len == 0) return err("the rule text is missing", .{});
    const raw = try std.mem.join(c.arena, " ", words.items);
    var project_path: []const u8 = "";
    if (project.len > 0) {
        project_path = dirPath(c, project) catch return err("--project must be absolute (or start with ~)", .{});
    }
    const text = if (project_path.len > 0)
        try oi.rules.absolutize(c.arena, raw, project_path)
    else
        raw;
    var rule = oi.rules.parse(effect, text) catch return err("invalid rule \"{s}\" (use tool or tool(pattern))", .{raw});
    rule.trusted = true;

    const mode: oi.config.RuleMode = if (eql(u8, sub, "add")) .add else .remove;
    const edit = if (project_path.len > 0)
        oi.config.editProjectRule(c.arena, c.io(), c.k.env, project_path, effect_name, raw, text, mode)
    else
        oi.config.editUserRule(c.arena, c.io(), c.k.env, effect_name, raw, text, mode);
    const done = edit catch |e| return err("could not save the rule: {s}", .{@errorName(e)});
    // The kernel in this process should agree with the file for any work the
    // command does afterwards. The set outlives this arena, so the rule text has
    // to live in the kernel's arena too (otherwise tool/spec dangle).
    const ka = c.k.arena.allocator();
    if (mode == .add) {
        const owned = ka.dupe(u8, text) catch return err("out of memory", .{});
        var live = oi.rules.parse(effect, owned) catch rule;
        live.trusted = true;
        c.k.cfg.permissions.add(ka, live) catch {};
    } else {
        _ = c.k.cfg.permissions.remove(effect, text);
    }
    if (!done.changed) {
        std.debug.print("{s}: {s} {s} (already {s})\n", .{
            effect_name, raw, done.path, if (mode == .add) "present" else "absent",
        });
        return 0;
    }
    std.debug.print("{s} {s} {s} → {s}\n", .{
        if (mode == .add) "added" else "removed", effect_name, raw, done.path,
    });
    return 0;
}

/// Waits until the daemon publishes its tunnel URL, at most about eight
/// seconds. Time out quietly: pair links then stay local, as they do on a
/// machine without a tunnel identity.
fn waitTunnel(a: Allocator, io: Io, port: u16, token: []const u8) void {
    const daemon = oi.api.daemon;
    const tries = 32;
    var i: usize = 0;
    while (i < tries) : (i += 1) {
        if (daemon.request(a, io, port, "GET", "/v1/info", token, "")) |res| {
            if (res.status == 200) {
                if (oi.json.parseOrNull(a, res.body)) |v| {
                    if (oi.json.str(v, "tunnel").len > 0) return;
                }
            }
        }
        if (i + 1 < tries) std.Io.sleep(io, .fromMilliseconds(250), .awake) catch return;
    }
}

fn err(comptime fmt: []const u8, args: anytype) u8 {
    std.debug.print("oi: " ++ fmt ++ "\n", args);
    return 1;
}

pub fn sessions(c: Ctx) !u8 {
    const list = try c.k.store.listSessions(c.arena, 30);
    if (list.len == 0) {
        std.debug.print("no sessions yet\n", .{});
        return 0;
    }

    // A session in a linked worktree belongs to the main repository's project.
    // The header appears only when one project spans more than one folder,
    // which is the worktree case; the list stays flat for a single folder.
    var resolver = oi.worktrees.Resolver.init(c.arena, c.io());
    var groups: std.ArrayList(Group) = .empty;
    for (list) |s| {
        const root = resolver.projectOf(s.cwd);
        const at: ?usize = for (groups.items, 0..) |g, i| {
            if (std.mem.eql(u8, g.root, root)) break i;
        } else null;
        if (at) |i| {
            try groups.items[i].add(c.arena, s);
        } else {
            try groups.append(c.arena, .{ .root = root });
            try groups.items[groups.items.len - 1].add(c.arena, s);
        }
    }
    var headers = false;
    for (groups.items) |g| {
        if (g.dirs.items.len > 1) headers = true;
    }

    var so: Stdout = .{};
    const w = so.init(c.io());
    for (groups.items) |g| {
        if (headers) {
            const n = g.rows.items.len;
            const folders = g.dirs.items.len;
            try w.print("project {s} · {d} session{s} in {d} folder{s}\n", .{
                g.root, n, if (n == 1) "" else "s", folders, if (folders == 1) "" else "s",
            });
        }
        for (g.rows.items) |s| {
            var day: [10]u8 = undefined;
            try w.print("{s}{s}  {s}  {d: >4} events  {s: <40}  {s}\n", .{
                if (headers) "  " else "", s.id, formatDate(&day, s.created_ns), @as(u64, @intCast(s.n_events)), util.firstLine(s.title, 40), s.cwd,
            });
        }
    }
    try w.flush();
    return 0;
}

/// Sessions of one project, in list order, with the folders they ran in.
const Group = struct {
    root: []const u8,
    rows: std.ArrayList(oi.Store.SessionInfo) = .empty,
    dirs: std.ArrayList([]const u8) = .empty,

    fn add(g: *Group, a: Allocator, s: oi.Store.SessionInfo) !void {
        try g.rows.append(a, s);
        for (g.dirs.items) |d| if (std.mem.eql(u8, d, s.cwd)) return;
        try g.dirs.append(a, s.cwd);
    }
};

/// YYYY-MM-DD of a Unix-epoch nanosecond timestamp (UTC).
pub fn formatDate(buf: *[10]u8, ns: i64) []const u8 {
    const secs: u64 = @intCast(@max(@divTrunc(ns, std.time.ns_per_s), 0));
    const day = (std.time.epoch.EpochSeconds{ .secs = secs }).getEpochDay();
    const yd = day.calculateYearDay();
    const md = yd.calculateMonthDay();
    return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}", .{ yd.year, md.month.numeric(), md.day_index + 1 }) catch "????-??-??";
}

/// The given session (id or prefix), or the most recent one.
pub fn resolveSession(c: Ctx, arg: []const u8) !?[]const u8 {
    if (arg.len > 0) {
        const info = try c.k.store.getSession(c.arena, arg) orelse return null;
        return info.id;
    }
    const list = try c.k.store.listSessions(c.arena, 1);
    return if (list.len > 0) list[0].id else null;
}

pub fn log(c: Ctx) !u8 {
    const arg = if (c.rest.len > 0) c.rest[0] else c.session;
    const sid = try resolveSession(c, arg) orelse return err("no such session", .{});
    var so: Stdout = .{};
    const w = so.init(c.io());
    oi.checkpoint.renderTree(c.k, c.arena, sid, w) catch |e| return err("{s}", .{@errorName(e)});
    try w.flush();
    return 0;
}

pub fn rewind(c: Ctx) !u8 {
    var target: []const u8 = "";
    var opts: oi.rewind.Options = .{};
    for (c.rest) |arg| {
        if (std.mem.eql(u8, arg, "--no-files")) {
            opts.files = false;
        } else if (std.mem.eql(u8, arg, "--force")) {
            opts.force = true;
        } else target = arg;
    }
    if (target.len == 0) {
        std.debug.print("usage: oi rewind <event-id> [-s session] [--no-files] [--force]\n", .{});
        return 2;
    }
    const ev = try c.k.store.getEvent(c.arena, target) orelse return err("no event {s}", .{target});
    if (c.session.len > 0) {
        const info = try c.k.store.getSession(c.arena, c.session);
        if (info == null or !std.mem.eql(u8, info.?.id, ev.session_id)) return err("that event belongs to another session", .{});
    }
    const res = oi.rewind.rewind(c.k, c.arena, ev.session_id, ev.id, opts) catch |e| return err("{s}", .{@errorName(e)});
    var so: Stdout = .{};
    const w = so.init(c.io());
    try w.print("session {s} head → {s} ({s})\n", .{ ev.session_id, oi.checkpoint.shortId(ev.id), ev.kind });
    if (res.summary.len > 0) try w.print("{s}\n", .{res.summary});
    try w.flush();
    return if (res.outcome.conflicts.len > 0 or res.outcome.failed.len > 0) 1 else 0;
}

pub fn checkpoint(c: Ctx) !u8 {
    const eql = std.mem.eql;
    if (c.rest.len < 2) {
        std.debug.print("usage: oi checkpoint export <session> [file] | oi checkpoint import <file>\n", .{});
        return 2;
    }
    var so: Stdout = .{};
    const w = so.init(c.io());
    if (eql(u8, c.rest[0], "export")) {
        const sid = try resolveSession(c, c.rest[1]) orelse return err("no such session", .{});
        const data = oi.checkpoint.exportSession(c.k, c.arena, sid) catch |e| return err("{s}", .{@errorName(e)});
        if (c.rest.len >= 3) {
            util.writeFile(c.io(), c.rest[2], data) catch |e| return err("write failed: {s}", .{@errorName(e)});
            std.debug.print("exported {s} → {s} ({d} bytes)\n", .{ sid, c.rest[2], data.len });
        } else try w.writeAll(data);
    } else if (eql(u8, c.rest[0], "import")) {
        const data = util.readFile(c.arena, c.io(), c.rest[1], 1 << 30) orelse return err("read failed: {s}", .{c.rest[1]});
        const sid = oi.checkpoint.importSession(c.k, c.arena, data, c.k.cfg.cwd) catch |e| switch (e) {
            error.SessionExists => return err("that session already exists in this store", .{}),
            error.NotACheckpoint => return err("not an oi checkpoint", .{}),
            else => return err("{s}", .{@errorName(e)}),
        };
        try w.print("imported {s} — resume with: oi -s {s}\n", .{ sid, sid });
    } else {
        std.debug.print("usage: oi checkpoint export|import ...\n", .{});
        return 2;
    }
    try w.flush();
    return 0;
}

pub fn serve(c: Ctx) !u8 {
    var opts: oi.serve.Options = .{ .models = serveModels };
    var allow: std.ArrayList([]const u8) = .empty;
    var daemonize = false;
    var port_given = false;
    var i: usize = 0;
    while (i < c.rest.len) : (i += 1) {
        if (std.mem.eql(u8, c.rest[i], "--port") and i + 1 < c.rest.len) {
            opts.port = std.fmt.parseInt(u16, c.rest[i + 1], 10) catch return err("--port needs a number", .{});
            port_given = true;
            i += 1;
        } else if (std.mem.eql(u8, c.rest[i], "--web")) {
            opts.web = true;
        } else if (std.mem.eql(u8, c.rest[i], "--daemon")) {
            daemonize = true;
        } else if (std.mem.eql(u8, c.rest[i], "--tunnel")) {
            opts.tunnel = true;
        } else if (std.mem.eql(u8, c.rest[i], "--token")) {
            opts.require_token = true;
        } else if (std.mem.eql(u8, c.rest[i], "--host")) {
            // bare --host: every interface, like vite
            if (i + 1 < c.rest.len and !std.mem.startsWith(u8, c.rest[i + 1], "-")) {
                opts.host = c.rest[i + 1];
                i += 1;
            } else opts.host = "0.0.0.0";
        } else if (std.mem.eql(u8, c.rest[i], "--allow-host") and i + 1 < c.rest.len) {
            try allow.append(c.arena, c.rest[i + 1]);
            i += 1;
        }
    }
    opts.allow_hosts = allow.items;
    if (daemonize) {
        // Start the same command as a detached child and wait until it answers.
        // The flags become the saved service settings, so `oi service start`
        // brings the same child back later.
        const wanted = if (port_given) opts.port else default_port;
        var saved = oi.api.daemon.readSettings(c.arena, c.io(), c.k.cfg.data_dir);
        saved.port = wanted;
        saved.web = opts.web;
        saved.tunnel = opts.tunnel or hasTunnelIdentity(c);
        saved.disabled = false;
        oi.api.daemon.writeSettings(c.arena, c.io(), c.k.cfg.data_dir, saved) catch |e| return err("cannot write service settings: {s}", .{@errorName(e)});
        const port = ensureDaemon(c, wanted, opts.web, saved.tunnel) catch |e| return err("cannot start the daemon: {s}", .{@errorName(e)});
        std.debug.print("oi serve: daemon running on http://127.0.0.1:{d}/\n", .{port});
        return 0;
    }
    var diag: Kernel.Diagnostic = .{};
    oi.plane.start(c.k, &diag) catch return err("{s}", .{diag.message()});
    return oi.serve.run(c.k, opts);
}

/// The port the daemon uses when the caller gives none. 4173 matches the local
/// bookmark the user already has.
pub const default_port: u16 = 4173;

/// Starts `oi serve` as a detached child when no healthy daemon is running, and
/// returns its port. A healthy daemon is reused, never duplicated.
/// The live supervisor's pid, from `<data>/supervisor.json`. A dead pid there
/// is last run's lock and is ignored.
fn supervisorPid(a: Allocator, io: Io, dir: []const u8) ?u32 {
    const path = std.fs.path.join(a, &.{ dir, "supervisor.json" }) catch return null;
    const data = oi.util.readFile(a, io, path, 1 << 12) orelse return null;
    const v = oi.json.parseOrNull(a, data) orelse return null;
    const pid: u32 = @intCast(@max(0, oi.json.int(v, "pid")));
    if (pid == 0 or !oi.platform.pidAlive(pid)) return null;
    return pid;
}

/// The port the live supervisor is keeping up, else the hint.
fn supervisorPort(a: Allocator, io: Io, dir: []const u8, fallback: u16) u16 {
    const path = std.fs.path.join(a, &.{ dir, "supervisor.json" }) catch return fallback;
    const data = oi.util.readFile(a, io, path, 1 << 12) orelse return fallback;
    const v = oi.json.parseOrNull(a, data) orelse return fallback;
    const port = oi.json.int(v, "port");
    return if (port > 0 and port <= 65535) @intCast(port) else fallback;
}

fn waitGone(io: Io, pid: u32, timeout_ms: i64) void {
    const deadline = oi.util.monoMs(io) + timeout_ms;
    while (oi.util.monoMs(io) < deadline and oi.platform.pidAlive(pid)) {
        Io.sleep(io, .fromMilliseconds(25), .awake) catch return;
    }
}

pub fn ensureDaemon(c: Ctx, port_hint: u16, web: bool, tunnel: bool) !u16 {
    const io = c.io();
    const a = c.arena;
    const daemon = oi.api.daemon;

    if (daemon.read(a, io, c.k.cfg.data_dir)) |info| {
        if (daemon.alive(io, info.port) and daemon.ours(a, io, info)) return info.port;
    }

    // A supervisor that is already restarting the daemon needs no second one:
    // wait for its child instead of racing it for the port.
    if (supervisorPid(a, io, c.k.cfg.data_dir) != null) {
        const watched = supervisorPort(a, io, c.k.cfg.data_dir, if (port_hint == 0) default_port else port_hint);
        if (daemon.waitHealthy(io, watched, 20000)) {
            _ = daemon.waitRecord(a, io, c.k.cfg.data_dir, watched, 3000);
            if (daemon.read(a, io, c.k.cfg.data_dir)) |info| {
                if (info.port == watched and daemon.ours(a, io, info)) return watched;
            }
        }
    }

    const port = daemon.pickPort(io, if (port_hint == 0) default_port else port_hint) orelse return error.NoPort;

    const exe = try std.process.executablePathAlloc(io, a);
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(a, &.{ exe, "supervise", "--port", try std.fmt.allocPrint(a, "{d}", .{port}) });
    if (web) try argv.append(a, "--web");
    if (tunnel and hasTunnelIdentity(c)) try argv.append(a, "--tunnel");

    // The child outlives this process: no pipes to wait on, no console window.
    // Clearing the inherit flag keeps a caller's stdout pipe out of the child,
    // so a script that started us does not wait for the daemon to exit.
    const inherit = oi.platform.clearInherit();
    defer oi.platform.restoreInherit(inherit);
    const child = std.process.spawn(io, .{
        .argv = argv.items,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
        .create_no_window = true,
    }) catch return error.SpawnFailed;
    _ = child;

    if (!daemon.waitHealthy(io, port, 20000)) return error.NotHealthy;
    // The record can land after health answers; a caller that reads it next
    // would otherwise report "stopped" for a daemon that is up.
    _ = daemon.waitRecord(a, io, c.k.cfg.data_dir, port, 3000);
    if (daemon.read(a, io, c.k.cfg.data_dir)) |info| {
        if (info.port == port and daemon.ours(a, io, info)) return port;
    }
    return error.NotOurs;
}

/// True when this machine already holds a tunnel identity, so a started daemon
/// can attach without creating anything new.
fn hasTunnelIdentity(c: Ctx) bool {
    const dir = oi.util.join(c.arena, &.{ c.k.cfg.data_dir, "tunnel" }) catch return false;
    const path = std.fs.path.join(c.arena, &.{ dir, "tunnel.json" }) catch return false;
    const f = std.Io.Dir.cwd().openFile(c.k.io, path, .{}) catch return false;
    f.close(c.k.io);
    return true;
}

/// `oi pair`: mint a code per link and print the links a browser or a phone can
/// open. Starts the daemon first when it is not running.
/// Parses `on|off|true|false|1|0`.
fn boolArg(v: []const u8) ?bool {
    const eql = std.mem.eql;
    if (eql(u8, v, "on") or eql(u8, v, "true") or eql(u8, v, "1") or eql(u8, v, "yes")) return true;
    if (eql(u8, v, "off") or eql(u8, v, "false") or eql(u8, v, "0") or eql(u8, v, "no")) return false;
    return null;
}

fn settingsLine(a: Allocator, s: oi.api.daemon.Settings) []const u8 {
    return std.fmt.allocPrint(a, "port {d} · web {s} · tunnel {s} · disabled {s}", .{
        s.port,
        if (s.web) "on" else "off",
        if (s.tunnel) "on" else "off",
        if (s.disabled) "yes" else "no",
    }) catch "";
}

/// Stops the daemon this machine recorded, and clears the record.
fn stopDaemon(c: Ctx) !bool {
    const daemon = oi.api.daemon;
    const io = c.io();
    // First the supervisor, or it starts the daemon again a moment later.
    if (supervisorPid(c.arena, io, c.k.cfg.data_dir)) |pid| {
        _ = daemon.terminate(io, pid);
        waitGone(io, pid, 3000);
    }
    const info = daemon.read(c.arena, io, c.k.cfg.data_dir) orelse {
        daemon.clear(c.arena, io, c.k.cfg.data_dir);
        return false;
    };
    if (!daemon.alive(io, info.port)) {
        daemon.clear(c.arena, io, c.k.cfg.data_dir);
        return false;
    }
    _ = daemon.terminate(io, info.pid);
    _ = daemon.waitStopped(io, info.port, 8000);
    daemon.clear(c.arena, io, c.k.cfg.data_dir);
    return true;
}

/// Starts the daemon for these settings, replacing a child whose flags differ.
fn startDaemon(c: Ctx, s: oi.api.daemon.Settings) !u16 {
    const daemon = oi.api.daemon;
    if (s.disabled) return error.Disabled;
    if (daemon.read(c.arena, c.io(), c.k.cfg.data_dir)) |info| {
        if (daemon.alive(c.io(), info.port) and daemon.ours(c.arena, c.io(), info)) {
            if (info.port == s.port and info.web == s.web and info.tunnel == s.tunnel) return info.port;
            _ = stopDaemon(c) catch {};
        }
    }
    return ensureDaemon(c, s.port, s.web, s.tunnel);
}

/// `oi tokens [revoke <id>]`: paired devices the daemon remembers.
pub fn tokens(c: Ctx) !u8 {
    const daemon = oi.api.daemon;
    const io = c.io();
    const a = c.arena;
    const info = daemon.read(a, io, c.k.cfg.data_dir) orelse
        return err("the daemon is not running; start it with `oi serve --daemon`", .{});
    if (!daemon.alive(io, info.port) or !daemon.ours(a, io, info)) {
        return err("the daemon on port {d} is not this data folder's daemon (it refused the token in serve.json); another oi daemon may hold the port", .{info.port});
    }

    if (c.rest.len > 0 and std.mem.eql(u8, c.rest[0], "revoke")) {
        if (c.rest.len < 2) return err("usage: oi tokens [revoke <id>]", .{});
        const path = std.fmt.allocPrint(a, "/v1/tokens/{s}", .{c.rest[1]}) catch return err("out of memory", .{});
        const res = daemon.request(a, io, info.port, "DELETE", path, info.token, "") orelse
            return err("the daemon is not answering", .{});
        if (res.status != 200) return err("revoke failed with HTTP {d}", .{res.status});
        std.debug.print("revoked {s}\n", .{c.rest[1]});
        return 0;
    }

    const res = daemon.request(a, io, info.port, "GET", "/v1/tokens", info.token, "") orelse
        return err("the daemon is not answering", .{});
    if (res.status != 200) return err("the daemon answered HTTP {d}", .{res.status});
    const v = oi.json.parseOrNull(a, res.body) orelse return err("unexpected reply from the daemon", .{});
    const list = oi.json.arr(v, "tokens");
    if (list.len == 0) {
        std.debug.print("no paired devices\n", .{});
        return 0;
    }
    var so: Stdout = .{};
    const w = so.init(io);
    for (list) |item| {
        if (item != .object) continue;
        var day: [10]u8 = undefined;
        const revoked = oi.json.int(item, "revoked_ns") != 0;
        try w.print("{s}  {s}  {s}  {s}{s}\n", .{
            oi.json.str(item, "id"),
            formatDate(&day, oi.json.int(item, "created_ns")),
            util.firstLine(oi.json.str(item, "name"), 30),
            if (revoked) "revoked" else "active",
            if (revoked) "" else "",
        });
    }
    try w.flush();
    return 0;
}

/// `oi service status|start|stop|restart|set|unset|autostart`.
pub fn service(c: Ctx) !u8 {
    const daemon = oi.api.daemon;
    const io = c.io();
    const a = c.arena;
    const eql = std.mem.eql;
    const sub = if (c.rest.len > 0) c.rest[0] else "status";
    var s = daemon.readSettings(a, io, c.k.cfg.data_dir);

    if (eql(u8, sub, "status")) {
        if (daemon.read(a, io, c.k.cfg.data_dir)) |info| {
            if (daemon.alive(io, info.port)) {
                if (!daemon.ours(a, io, info)) {
                    std.debug.print("port {d} answers, but not with this data folder's token: another oi daemon holds the port\n", .{info.port});
                    std.debug.print("{s}\n", .{settingsLine(a, s)});
                    return 1;
                }
                std.debug.print("{s}\n", .{info.url});
                std.debug.print("{s}\n", .{settingsLine(a, s)});
                return 0;
            }
        }
        // No record, or a dead one: the configured port may still answer.
        if (daemon.alive(io, s.port)) {
            std.debug.print("http://127.0.0.1:{d}\n", .{s.port});
            std.debug.print("{s}\n", .{settingsLine(a, s)});
            return 0;
        }
        // The supervisor is up but its child is not answering yet: it is on
        // its way back, not stopped.
        if (supervisorPid(a, io, c.k.cfg.data_dir) != null) {
            std.debug.print("restarting\n", .{});
            std.debug.print("{s}\n", .{settingsLine(a, s)});
            return 0;
        }
        std.debug.print("stopped\n", .{});
        std.debug.print("{s}\n", .{settingsLine(a, s)});
        return 0;
    }
    if (eql(u8, sub, "start") or eql(u8, sub, "restart")) {
        if (eql(u8, sub, "restart")) _ = stopDaemon(c) catch {};
        const port = startDaemon(c, s) catch |e| switch (e) {
            error.Disabled => return err("the service is disabled; run `oi service set disabled false`", .{}),
            else => return err("cannot start the daemon: {s}", .{@errorName(e)}),
        };
        std.debug.print("oi service: running on http://127.0.0.1:{d}/\n", .{port});
        return 0;
    }
    if (eql(u8, sub, "stop")) {
        const stopped = try stopDaemon(c);
        if (stopped) std.debug.print("stopped\n", .{}) else std.debug.print("the daemon was not running\n", .{});
        return 0;
    }
    if (eql(u8, sub, "set") or eql(u8, sub, "unset")) {
        if (c.rest.len < 2) return err("usage: oi service set|unset <port|web|tunnel|disabled> [value]", .{});
        const key = c.rest[1];
        const value = if (c.rest.len > 2) c.rest[2] else "";
        const before = s;
        if (eql(u8, key, "port")) {
            if (eql(u8, sub, "unset")) {
                s.port = 4173;
            } else {
                const p = std.fmt.parseInt(u16, value, 10) catch return err("port must be a number", .{});
                if (p == 0) return err("port must be between 1 and 65535", .{});
                s.port = p;
            }
        } else if (eql(u8, key, "web") or eql(u8, key, "tunnel") or eql(u8, key, "disabled")) {
            const b = if (eql(u8, sub, "unset")) blk: {
                // defaults: web and tunnel on, disabled off
                break :blk !eql(u8, key, "disabled");
            } else boolArg(value) orelse return err("{s} must be on or off", .{key});
            if (eql(u8, key, "web")) s.web = b;
            if (eql(u8, key, "tunnel")) s.tunnel = b;
            if (eql(u8, key, "disabled")) s.disabled = b;
        } else {
            return err("unknown setting {s} (port, web, tunnel, disabled)", .{key});
        }
        daemon.writeSettings(a, io, c.k.cfg.data_dir, s) catch |e| return err("cannot write settings: {s}", .{@errorName(e)});
        // A running child keeps the flags it started with; restart it when they move.
        if (before.port != s.port or before.web != s.web or before.tunnel != s.tunnel) {
            if (daemon.read(a, io, c.k.cfg.data_dir)) |info| {
                if (daemon.alive(io, info.port) and daemon.ours(a, io, info) and !s.disabled) {
                    _ = stopDaemon(c) catch {};
                    const port = startDaemon(c, s) catch |e| return err("settings saved, but the restart failed: {s}", .{@errorName(e)});
                    std.debug.print("oi service: restarted on http://127.0.0.1:{d}/\n", .{port});
                    std.debug.print("{s}\n", .{settingsLine(a, s)});
                    return 0;
                }
            }
        }
        std.debug.print("{s}\n", .{settingsLine(a, s)});
        return 0;
    }
    if (eql(u8, sub, "autostart")) {
        const v = if (c.rest.len > 1) c.rest[1] else "status";
        if (eql(u8, v, "status")) {
            std.debug.print("{s}\n", .{if (daemon.autostart(io)) "on" else "off"});
            return 0;
        }
        const on = boolArg(v) orelse return err("usage: oi service autostart on|off|status", .{});
        const exe = std.process.executablePathAlloc(io, a) catch return err("cannot find this executable", .{});
        daemon.setAutostart(a, io, exe, on) catch |e| switch (e) {
            error.Unsupported => return err("autostart is wired for Windows only; add `oi service start` to your session manager", .{}),
            else => return err("cannot change autostart: {s}", .{@errorName(e)}),
        };
        std.debug.print("autostart {s}\n", .{if (on) "on" else "off"});
        return 0;
    }
    return err("usage: oi service status|start|stop|restart|set|unset|autostart", .{});
}

/// One printed link and the code minted for it. Per-link codes are bound to
/// the link's host; the top-level `code` stays unbound for the QR and older
/// clients that try every address with one code.
const PairLink = struct { url: []const u8, code: []const u8 };

/// True for an address a phone cannot reach.
fn isLoopbackUrl(url: []const u8) bool {
    return std.mem.startsWith(u8, url, "http://127.0.0.1") or
        std.mem.startsWith(u8, url, "http://localhost") or
        std.mem.startsWith(u8, url, "http://[::1]");
}

pub fn pair(c: Ctx) !u8 {
    const io = c.io();
    const a = c.arena;
    const daemon = oi.api.daemon;

    var port: u16 = default_port;
    var port_given = false;
    for (c.rest, 0..) |arg, i| {
        if (std.mem.eql(u8, arg, "--port") and i + 1 < c.rest.len) {
            port = std.fmt.parseInt(u16, c.rest[i + 1], 10) catch return err("--port needs a number", .{});
            port_given = true;
        }
    }
    const settings = daemon.readSettings(a, io, c.k.cfg.data_dir);
    if (settings.disabled) return err("the service is disabled; run `oi service set disabled false`", .{});
    if (!port_given) port = settings.port;
    const actual = ensureDaemon(c, port, settings.web, settings.tunnel) catch |e| return err("cannot start the daemon: {s}", .{@errorName(e)});
    const info = daemon.read(a, io, c.k.cfg.data_dir) orelse return err("the daemon wrote no serve record", .{});

    // The public URL appears only once the bridge is attached. A link printed
    // before that is a route the relay does not serve yet, which a phone opens
    // as an expiry page. Wait for the attach, then mint codes for live links.
    if (settings.tunnel) waitTunnel(a, io, actual, info.token);

    const res = daemon.request(a, io, actual, "POST", "/v1/pair", info.token, "") orelse
        return err("the daemon is not answering on port {d}", .{actual});
    if (res.status == 401) return err("the daemon on port {d} refused the token in serve.json; another oi daemon holds the port (run `oi service restart`, or change the port)", .{actual});
    if (res.status != 200) return err("pairing failed with HTTP {d}", .{res.status});
    const v = oi.json.parseOrNull(a, res.body) orelse return err("unexpected reply from the daemon", .{});
    const code = oi.json.str(v, "code");
    if (code.len == 0) return err("the daemon returned no code", .{});

    var local: PairLink = .{
        .url = std.fmt.allocPrint(a, "http://127.0.0.1:{d}", .{actual}) catch return err("out of memory", .{}),
        .code = code,
    };
    var remotes: std.ArrayList(PairLink) = .empty;
    // A daemon that mints one code per link lists them in `links`. Older daemons
    // send one code for every URL, so fall back to that shape and say so.
    var per_link = false;
    for (oi.json.arr(v, "links")) |item| {
        if (item != .object) continue;
        const url = oi.json.str(item, "url");
        const link_code = oi.json.str(item, "code");
        if (url.len == 0 or link_code.len == 0) continue;
        per_link = true;
        if (std.mem.eql(u8, oi.json.str(item, "kind"), "local")) {
            local = .{ .url = url, .code = link_code };
        } else {
            try remotes.append(a, .{ .url = url, .code = link_code });
        }
    }
    if (!per_link) {
        for (oi.json.arr(v, "urls")) |u| {
            const url = oi.json.asStr(u) orelse continue;
            if (isLoopbackUrl(url)) continue;
            try remotes.append(a, .{ .url = url, .code = code });
        }
        if (remotes.items.len == 0) {
            // Older daemons list only the local and tunnel addresses here, so
            // ask /v1/info for the machine's network addresses.
            if (daemon.request(a, io, actual, "GET", "/v1/info", info.token, "")) |info_res| {
                if (info_res.status == 200) {
                    if (oi.json.parseOrNull(a, info_res.body)) |iv| {
                        for (oi.json.arr(iv, "urls")) |u| {
                            const url = oi.json.asStr(u) orelse continue;
                            if (isLoopbackUrl(url)) continue;
                            try remotes.append(a, .{ .url = url, .code = code });
                        }
                    }
                }
            }
        }
    }

    std.debug.print("\n  One code per link. Each link works for 5 minutes, on any device.\n\n", .{});
    std.debug.print("  This machine (open this link here):\n", .{});
    std.debug.print("    {s}/auth/connect/{s}\n", .{ local.url, local.code });
    if (remotes.items.len > 0) {
        std.debug.print("\n  Another device (open on the phone, or scan the QR):\n", .{});
        for (remotes.items) |link| std.debug.print("    {s}/auth/connect/{s}\n", .{ link.url, link.code });
        if (!per_link) std.debug.print("\n  This daemon is older: all of these links share one code.\n", .{});
    }

    if (remotes.items.len == 0) {
        std.debug.print("\n  No public address: a phone cannot reach this daemon. Start one with a tunnel to add one.\n\n", .{});
        return 0;
    }

    // The QR carries a public URL: a phone cannot open a loopback link. It
    // carries the unbound top-level code, so a client may try every listed
    // address with the same code; per-link codes in `links` are host-bound.
    const target = remotes.items[0];
    const shared = oi.json.str(v, "code");
    const qr_code = if (shared.len > 0) shared else target.code;
    var arr = oi.json.emptyArray(a);
    for (remotes.items) |link| try arr.array.append(.{ .string = link.url });
    var obj = oi.json.emptyObject();
    try obj.object.put(a, "code", .{ .string = qr_code });
    try obj.object.put(a, "urls", arr);
    const name = oi.json.str(v, "name");
    if (name.len > 0) try obj.object.put(a, "name", .{ .string = name });
    const payload = try oi.json.stringify(a, obj);
    const styled = Io.File.stderr().isTty(io) catch false;
    if (qr.printable(a, payload, 2, "  ", styled)) |block| {
        std.debug.print("\n  The QR carries {s}/auth/connect/{s}\n", .{ target.url, qr_code });
        std.debug.print("\n  Scan it with the phone camera:\n\n", .{});
        // One call: the image, its indent and its resets go out together.
        std.debug.print("{s}", .{block});
    } else |e| {
        std.debug.print("\n  (no QR Code: {s})\n", .{@errorName(e)});
    }
    std.debug.print("\n", .{});
    return 0;
}


/// GET /models for `oi serve`: the rows `oi models` shows by default
/// (providers with credentials, plus the default model's provider).
fn serveModels(k: *Kernel, a: Allocator) Allocator.Error![]const u8 {
    const rows = try modelRows(k, a, "", false, oi.secrets.keychainAccounts(a, k.io));
    var b: std.ArrayList(u8) = .empty;
    try b.print(a, "{{\"current\":{f},\"effort\":{f},\"fast\":{},\"models\":[", .{ oi.json.fmtString(try k.model.ref(a)), oi.json.fmtString(k.cfg.effort), k.cfg.fast });
    for (rows, 0..) |r, n| {
        const pname = if (k.catalog.providers.get(r.m.provider)) |p| p.name else r.m.provider;
        try b.print(a, "{s}{{\"id\":{f},\"name\":{f},\"provider\":{f},\"provider_name\":{f},\"connected\":{},", .{
            if (n > 0) "," else "", oi.json.fmtString(r.ref), oi.json.fmtString(r.m.name), oi.json.fmtString(r.m.provider), oi.json.fmtString(pname), r.cred,
        });
        try oi.serve.modelCaps(&b, a, r.m);
        try b.append(a, '}');
    }
    try b.appendSlice(a, "]}");
    return b.items;
}

pub fn replay(c: Ctx) !u8 {
    if (c.rest.len < 1) {
        std.debug.print("usage: oi replay <session> [--plugin a.js ...] [--vs b.js ...] [--deep]\n", .{});
        return 2;
    }
    const sid = try resolveSession(c, c.rest[0]) orelse return err("no such session", .{});
    var a: std.ArrayList([]const u8) = .empty;
    var b: std.ArrayList([]const u8) = .empty;
    var has_vs = false;
    var deep = false;
    var i: usize = 1;
    while (i < c.rest.len) : (i += 1) {
        if (std.mem.eql(u8, c.rest[i], "--deep")) {
            deep = true;
        } else if (std.mem.eql(u8, c.rest[i], "--plugin")) {
            if (i + 1 < c.rest.len) try a.append(c.arena, c.rest[i + 1]);
            i += 1;
        } else if (std.mem.eql(u8, c.rest[i], "--vs")) {
            has_vs = true;
            if (i + 1 < c.rest.len) try b.append(c.arena, c.rest[i + 1]);
            i += 1;
        }
    }
    return oi.replay.main(c.k, c.arena, sid, a.items, b.items, has_vs, deep);
}

// ---- doctor -------------------------------------------------------------------------

extern "c" fn JS_GetVersion() [*:0]const u8;

/// "3h12m", "2d4h", "45s".
pub fn formatAge(buf: []u8, secs_in: i64) []const u8 {
    const secs: u64 = @intCast(@max(secs_in, 0));
    const d = secs / 86400;
    const h = secs % 86400 / 3600;
    const m = secs % 3600 / 60;
    return (if (d > 0)
        std.fmt.bufPrint(buf, "{d}d{d}h", .{ d, h })
    else if (h > 0)
        std.fmt.bufPrint(buf, "{d}h{d}m", .{ h, m })
    else if (m > 0)
        std.fmt.bufPrint(buf, "{d}m{d}s", .{ m, secs % 60 })
    else
        std.fmt.bufPrint(buf, "{d}s", .{secs})) catch "?";
}

pub fn doctor(c: Ctx) !u8 {
    const k = c.k;
    var so: Stdout = .{};
    const w = so.init(c.io());
    var sb: [128]u8 = undefined;
    try w.print("oi          {s}\n", .{oi.version});
    try w.print("binary      {s}\n", .{k.self_exe});
    try w.print("quickjs-ng  {s}\n", .{std.mem.span(JS_GetVersion())});
    try w.print("sqlite      {s}\n", .{oi.sqlite.version()});
    try w.print("store       {s}\n", .{k.cfg.db_path});
    try w.print("shell       {s}\n", .{try oi.platform.shellPath(c.arena, c.io(), k.env)});
    try w.print("sandbox     {s} (mode {s}, network {s})\n", .{ oi.sandbox.describe(&sb), @tagName(k.cfg.sandbox), if (k.cfg.network) "on" else "off" });
    try w.print("permission  {s}\n", .{k.cfg.mode.name()});
    const m = k.model;
    try w.print("model       {s} · {s} · effort {s}\n", .{ k.cfg.model, m.api.name(), if (m.reasoning) m.effort(k.cfg.effort) else "n/a" });
    try w.print("endpoint    {s}\n", .{m.base_url});
    var msg: []const u8 = "";
    if (oi.llm.credential(k, c.arena, m, &msg)) |cred| {
        try w.print("credential  {s}\n", .{cred.source});
    } else |_| try w.print("credential  missing: {s}\n", .{msg});
    var n: usize = 0;
    for (k.catalog.providers.values()) |p| n += p.models.count();
    var ab: [32]u8 = undefined;
    const where = if (oi.catalog.cacheAgeSeconds(c.arena, c.io(), k.env)) |age|
        try std.fmt.allocPrint(c.arena, "catalog cache, {s} old", .{formatAge(&ab, age)})
    else
        "built-in only; `oi models --refresh` for the full catalog";
    try w.print("catalog     {d} models in {d} providers ({s})\n", .{ n, k.catalog.providers.count(), where });
    try w.writeAll("keys found ");
    var any_key = false;
    for ([_][]const u8{ "anthropic", "openai", "google", "opencode", "openrouter", "xai", "groq", "deepseek", "mistral" }) |pid| {
        const p = k.catalog.get(pid) orelse continue;
        for (p.env) |e| {
            if (util.getenv(k.env, e).len > 0) {
                try w.print(" {s}({s})", .{ pid, e });
                any_key = true;
                break;
            }
        }
    }
    try w.writeAll(if (any_key) "\n" else " none in env\n");
    const accounts = oi.secrets.keychainAccounts(c.arena, c.io());
    try w.writeAll("logins     ");
    var any_login = false;
    for (oi.subscription.all) |kind| if (oi.subscription.signedIn(c.arena, c.io(), kind, accounts)) {
        try w.print(" {s}", .{kind.info().id});
        any_login = true;
    };
    try w.writeAll(if (any_login) "\n" else " none (`oi login codex|grok`)\n");
    try w.print("secrets     {d} value(s) tracked for redaction\n", .{k.secrets.items.items.len});
    try oi.skills.doctor(k, w);
    try oi.plane.doctor(k, w);
    try w.flush();
    return 0;
}

// ---- secret -------------------------------------------------------------------------

/// `oi secret set <name>`: the value comes from stdin. Needs no kernel.
pub fn secret(arena: Allocator, io: Io, rest: []const []const u8) u8 {
    if (rest.len != 2 or !std.mem.eql(u8, rest[0], "set")) {
        std.debug.print("usage: oi secret set <name>   (value is read from stdin)\n", .{});
        return 2;
    }
    var buf: [4096]u8 = undefined;
    var r = Io.File.stdin().readerStreaming(io, &buf);
    const data = r.interface.allocRemaining(arena, .limited(1 << 20)) catch return err("could not read stdin", .{});
    const v = std.mem.trimEnd(u8, data, "\r\n");
    if (v.len == 0) return err("empty secret", .{});
    if (!oi.secrets.keychainSet(arena, io, rest[1], v)) return err("could not store the secret: the OS keychain refused it and the fallback file is not writable", .{});
    std.debug.print("stored {s} in {s}\n", .{ rest[1], oi.secrets.storeOf(arena, io, rest[1]) });
    return 0;
}

// ---- models and providers -----------------------------------------------------------

pub const ProviderStatus = struct {
    connected: bool = false,
    /// Where the credential comes from, or why none is needed.
    how: []const u8 = "",
};

fn contains(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

/// How a provider authenticates right now, in llm.credential's order.
/// `keyed` lists keychain accounts (secrets.keychainAccounts); on macOS it
/// is empty, so keychain keys show up only once checked by name.
pub fn providerStatus(a: Allocator, env: *const std.process.Environ.Map, p: *const oi.catalog.Provider, keyed: []const []const u8) ProviderStatus {
    if (oi.subscription.Kind.of(p.id)) |kind| {
        if (contains(keyed, kind.item())) return .{ .connected = true, .how = std.fmt.allocPrint(a, "oi login {s}", .{kind.info().id}) catch "oi login" };
        return .{ .how = std.fmt.allocPrint(a, "{s} plan · enter to sign in", .{kind.info().plans}) catch "" };
    }
    if (p.api_key.env.len > 0) {
        if (util.getenv(env, p.api_key.env).len > 0) return .{ .connected = true, .how = p.api_key.env };
        return .{ .how = std.fmt.allocPrint(a, "config expects ${s}", .{p.api_key.env}) catch "" };
    }
    if (p.api_key.keychain.len > 0 and contains(keyed, p.api_key.keychain)) return .{ .connected = true, .how = "stored key" };
    if (std.mem.eql(u8, p.id, "anthropic") and util.getenv(env, "ANTHROPIC_AUTH_TOKEN").len > 0) return .{ .connected = true, .how = "ANTHROPIC_AUTH_TOKEN" };
    for (p.env) |e| if (util.getenv(env, e).len > 0) return .{ .connected = true, .how = e };
    if (contains(keyed, p.id)) return .{ .connected = true, .how = "stored key" };
    const opencode = std.mem.eql(u8, p.id, "opencode");
    if (!opencode and oi.llm.isLocalUrl(p.base_url)) return .{ .connected = true, .how = "local, no key needed" };
    if (opencode) return .{ .how = "free models work without a key" };
    return .{};
}

/// Non-allocating check of whether a provider currently has credentials.
pub fn isProviderConnected(env: *const std.process.Environ.Map, p: *const oi.catalog.Provider, keyed: []const []const u8) bool {
    if (oi.subscription.Kind.of(p.id)) |kind| return contains(keyed, kind.item());
    if (p.api_key.env.len > 0) return util.getenv(env, p.api_key.env).len > 0;
    if (p.api_key.keychain.len > 0 and contains(keyed, p.api_key.keychain)) return true;
    if (std.mem.eql(u8, p.id, "anthropic") and util.getenv(env, "ANTHROPIC_AUTH_TOKEN").len > 0) return true;
    for (p.env) |e| if (util.getenv(env, e).len > 0) return true;
    if (contains(keyed, p.id)) return true;
    const opencode = std.mem.eql(u8, p.id, "opencode");
    return !opencode and oi.llm.isLocalUrl(p.base_url);
}

/// First-party providers and the main gateways first, then everything else.
pub fn providerRank(pid: []const u8) u8 {
    const ranks = [_]struct { []const u8, u8 }{
        .{ "anthropic", 0 }, .{ "openai", 1 }, .{ "google", 2 },   .{ "opencode", 3 }, .{ "openrouter", 4 },
        .{ "codex", 3 },     .{ "grok", 3 },   .{ "xai", 5 },      .{ "mistral", 5 },  .{ "deepseek", 5 },
        .{ "groq", 5 },      .{ "ollama", 6 }, .{ "lmstudio", 6 },
    };
    for (ranks) |r| if (std.mem.eql(u8, r[0], pid)) return r[1];
    return 10;
}

pub const ModelRow = struct {
    ref: []const u8,
    m: oi.catalog.Model,
    cred: bool,
};

/// Catalog models matching `query` (lower case), first-party providers
/// first. With no query and !all, only providers with a credential (and
/// the current one) are listed.
pub fn modelRows(k: *Kernel, a: Allocator, query: []const u8, all: bool, keyed: []const []const u8) Allocator.Error![]ModelRow {
    // A provider refresh writes the catalog cache; pick it up here so the web
    // picker shows the new models.
    k.refreshCatalogIfChanged();
    var rows: std.ArrayList(ModelRow) = .empty;
    var ref_buf: [256]u8 = undefined;
    for (k.catalog.providers.values()) |p| {
        const has_cred = isProviderConnected(k.env, p, keyed);
        if (query.len == 0 and !all and !has_cred and !std.mem.eql(u8, p.id, k.model.provider)) continue;
        for (p.models.values()) |m| {
            if (m.api == .unsupported) continue;
            if (query.len > 0) {
                const ref_tmp = std.fmt.bufPrint(&ref_buf, "{s}/{s}", .{ p.id, m.id }) catch null;
                if (ref_tmp) |rt| {
                    if (std.ascii.findIgnoreCase(rt, query) == null and std.ascii.findIgnoreCase(m.name, query) == null) continue;
                } else {
                    const tmp = try std.fmt.allocPrint(a, "{s}/{s}", .{ p.id, m.id });
                    if (std.ascii.findIgnoreCase(tmp, query) == null and std.ascii.findIgnoreCase(m.name, query) == null) continue;
                    try rows.append(a, .{ .ref = tmp, .m = m, .cred = has_cred });
                    continue;
                }
            }
            const ref = try std.fmt.allocPrint(a, "{s}/{s}", .{ p.id, m.id });
            try rows.append(a, .{ .ref = ref, .m = m, .cred = has_cred });
        }
    }
    std.mem.sort(ModelRow, rows.items, {}, struct {
        fn less(_: void, x: ModelRow, y: ModelRow) bool {
            const rx = providerRank(x.m.provider);
            const ry = providerRank(y.m.provider);
            if (rx != ry) return rx < ry;
            return std.mem.order(u8, x.ref, y.ref) == .lt;
        }
    }.less);
    return rows.items;
}

fn refreshError(e: oi.catalog.RefreshError) []const u8 {
    return switch (e) {
        error.Offline => "OI_OFFLINE is set",
        error.FetchFailed => "download failed",
        error.InvalidRegistry => "the registry is not valid JSON",
        error.WriteFailed => "cannot write the cache",
        error.OutOfMemory => "out of memory",
    };
}

pub fn models(c: Ctx) !u8 {
    const k = c.k;
    var query: []const u8 = "";
    var refresh = false;
    var all = false;
    for (c.rest) |a| {
        if (std.mem.eql(u8, a, "--refresh")) {
            refresh = true;
        } else if (std.mem.eql(u8, a, "--all")) {
            all = true;
        } else query = try std.ascii.allocLowerString(c.arena, a);
    }
    // `--refresh <provider>` asks that provider's own /models endpoint; the
    // catalog's registry endpoint only carries what upstream published.
    var provider: []const u8 = "";
    if (refresh and query.len > 0 and k.catalog.providers.get(query) != null) {
        provider = query;
        query = "";
    }
    // load cached catalog from disk before deciding whether a network refresh is needed
    if (!refresh) k.ensureCatalogLoaded();
    if (provider.len > 0) {
        const r = provider_models.refresh(k, c.arena, provider) catch |e| {
            std.debug.print("oi models: cannot refresh {s}: {s}\n", .{ provider, @errorName(e) });
            return 1;
        };
        std.debug.print("{s}: {d} → {d} models", .{ provider, r.before, r.after });
        for (r.added) |mid| std.debug.print(" +{s}", .{mid});
        std.debug.print("\n", .{});
        query = provider;
    } else if (refresh or !k.catalog.loaded) {
        if (oi.catalog.refresh(k)) |_| {
            if (refresh) std.debug.print("refreshed the model catalog → {s}\n", .{try oi.catalog.cachePath(c.arena, k.env)});
        } else |e| {
            std.debug.print("oi: could not refresh the model registry: {s}\n", .{refreshError(e)});
            if (refresh) return 1;
        }
    }
    // the model lists of signed-in subscriptions
    if (refresh and oi.util.getenv(k.env, "OI_OFFLINE").len == 0) oi.subscription.refreshModels(k, c.arena);
    const rows = try modelRows(k, c.arena, query, all, oi.secrets.keychainAccounts(c.arena, c.io()));
    if (rows.len == 0) {
        std.debug.print("no models match (providers with a key in the environment are shown by default; --all for everything)\n", .{});
        return 1;
    }
    var so: Stdout = .{};
    const w = so.init(c.io());
    try w.print("{s: <46} {s: <20} {s: >8} {s: >8} {s: >16}  {s}\n", .{ "MODEL", "API", "CONTEXT", "MAX OUT", "$/MTok in/out", "" });
    for (rows) |r| {
        var cb: [48]u8 = undefined;
        const cost = if (r.m.cost.input > 0 or r.m.cost.output > 0) std.fmt.bufPrint(&cb, "{d:.2}/{d:.2}", .{ r.m.cost.input, r.m.cost.output }) catch "-" else "-";
        var b1: [16]u8 = undefined;
        var b2: [16]u8 = undefined;
        try w.print("{s: <46} {s: <20} {s: >8} {s: >8} {s: >16}  {s}{s}{s}{s}\n", .{
            r.ref,
            r.m.api.name(),
            util.humanTokens(&b1, r.m.context_window),
            util.humanTokens(&b2, r.m.max_output),
            cost,
            if (r.m.reasoning) "reasoning " else "",
            if (r.m.images) "images " else "",
            if (r.cred) "" else if (oi.subscription.Kind.of(r.m.provider) != null) "(not signed in)" else "(no key)",
            if (std.mem.eql(u8, r.ref, k.cfg.model)) " ← current" else "",
        });
    }
    try w.flush();
    if (!all and query.len == 0) std.debug.print("\x1b[2m(showing providers with credentials; `oi models <query>` searches everything, --all lists all)\x1b[0m\n", .{});
    return 0;
}
