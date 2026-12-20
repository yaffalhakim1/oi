//! Event-sourced session tree in SQLite.
//!
//! Every model call, tool result, plugin reload and human message is an
//! immutable row; a session's `head` names the leaf the next append hangs
//! off. Rewinding moves the head, so the next append starts a new branch and
//! nothing is ever deleted.
//!
//! A Store is one SQLite connection and must be used from one thread. Read
//! paths that run beside the kernel (the HTTP daemon) open their own.

const Store = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const json = @import("json.zig");
const sqlite = @import("sqlite.zig");
const util = @import("util.zig");

db: sqlite.Db,
io: Io,

pub const Error = error{ Sqlite, OutOfMemory, NotFound };

const schema =
    \\PRAGMA journal_mode = WAL;
    \\PRAGMA foreign_keys = ON;
    \\PRAGMA temp_store = MEMORY;
    \\PRAGMA cache_size = -1000;
    \\PRAGMA journal_size_limit = 16777216;
    \\CREATE TABLE IF NOT EXISTS sessions (
    \\  id          TEXT PRIMARY KEY,
    \\  created_ns  INTEGER NOT NULL,
    \\  head        TEXT,
    \\  cwd         TEXT NOT NULL,
    \\  title       TEXT NOT NULL DEFAULT ''
    \\);
    \\CREATE TABLE IF NOT EXISTS events (
    \\  id          TEXT PRIMARY KEY,
    \\  parent_id   TEXT REFERENCES events(id),
    \\  session_id  TEXT NOT NULL,
    \\  ts_ns       INTEGER NOT NULL,
    \\  kind        TEXT NOT NULL,
    \\  plugin_id   TEXT,
    \\  tokens_in   INTEGER DEFAULT 0,
    \\  tokens_out  INTEGER DEFAULT 0,
    \\  tainted     INTEGER DEFAULT 0,
    \\  payload     BLOB NOT NULL
    \\);
    \\CREATE INDEX IF NOT EXISTS idx_session_parent ON events(session_id, parent_id);
    \\CREATE INDEX IF NOT EXISTS idx_events_session ON events(session_id, id);
    \\CREATE TABLE IF NOT EXISTS mcp_catalog (
    \\  server      TEXT NOT NULL,
    \\  name        TEXT NOT NULL,
    \\  description TEXT NOT NULL,
    \\  schema      TEXT NOT NULL,
    \\  fetched_ns  INTEGER NOT NULL,
    \\  PRIMARY KEY (server, name)
    \\);
;

pub const Event = struct {
    id: []const u8,
    parent_id: []const u8 = "",
    session_id: []const u8,
    ts_ns: i64 = 0,
    kind: []const u8,
    plugin_id: []const u8 = "",
    tokens_in: i64 = 0,
    tokens_out: i64 = 0,
    tainted: bool = false,
    /// JSON document.
    payload: []const u8,
};

pub const SessionInfo = struct {
    id: []const u8,
    created_ns: i64,
    /// Time of the session's latest event, or its creation time when empty.
    updated_ns: i64,
    head: []const u8,
    cwd: []const u8,
    title: []const u8,
    n_events: i64,
    /// Set for a sub-agent's session: the session that spawned it.
    parent_session: []const u8 = "",
    /// The parent's `agent_spawn` event.
    spawn_event: []const u8 = "",
    /// Agent profile name.
    agent: []const u8 = "",
    /// Hidden from the default session list (archive).
    archived: bool = false,
    /// The last model this session ran ("" when unknown).
    model: []const u8 = "",
    /// The agent profile the session was last told to use ("" = root default).
    agent_sel: []const u8 = "",
    /// The reasoning effort selected for the session ("" = the configured one).
    effort: []const u8 = "",
    /// Fast mode selected for the session (null = the configured setting).
    fast: ?bool = null,
};

pub const SessionOptions = struct {
    /// Keeps an imported session's identity.
    id: ?[]const u8 = null,
    parent_session: []const u8 = "",
    spawn_event: []const u8 = "",
    agent: []const u8 = "",
    /// Initial head: a forked sub-agent's session starts on an event of
    /// its parent's tree (paths walk parent ids across sessions).
    head: []const u8 = "",
    title: []const u8 = "",
};

pub const AppendOptions = struct {
    plugin_id: []const u8 = "",
    tokens_in: i64 = 0,
    tokens_out: i64 = 0,
    tainted: bool = false,
};

/// Opens (creating) the store. `msg` receives SQLite's message on failure.
pub fn open(io: Io, db_path: []const u8, msg: *[256]u8) error{Sqlite}!Store {
    const db = sqlite.Db.open(db_path) catch {
        _ = std.fmt.bufPrint(msg, "cannot open {s}", .{db_path}) catch {};
        return error.Sqlite;
    };
    db.exec(schema) catch {
        _ = std.fmt.bufPrint(msg, "schema: {s}", .{db.errmsg()}) catch {};
        db.close();
        return error.Sqlite;
    };
    migrate(db) catch {
        _ = std.fmt.bufPrint(msg, "migration: {s}", .{db.errmsg()}) catch {};
        db.close();
        return error.Sqlite;
    };
    return .{ .db = db, .io = io };
}

/// A connection to an existing database without schema DDL or migrations.
/// For small writes made by connection threads while the kernel thread owns
/// the main connection.
pub fn openExisting(io: Io, db_path: []const u8, msg: *[256]u8) error{Sqlite}!Store {
    const db = sqlite.Db.open(db_path) catch {
        _ = std.fmt.bufPrint(msg, "cannot open {s}", .{db_path}) catch {};
        return error.Sqlite;
    };
    return .{ .db = db, .io = io };
}

/// Lightweight read-only connection (no schema DDL, WAL switch, or migrations).
/// Falls back to `open` for in-memory DBs or uninitialized paths.
pub fn openReadOnly(io: Io, db_path: []const u8, msg: *[256]u8) error{Sqlite}!Store {
    if (std.mem.eql(u8, db_path, ":memory:")) return open(io, db_path, msg);
    const db = sqlite.Db.openReadOnly(db_path) catch return open(io, db_path, msg);
    db.exec("PRAGMA temp_store = MEMORY; PRAGMA cache_size = -512;") catch {};
    return .{ .db = db, .io = io };
}

/// Schema migrations, keyed on `PRAGMA user_version`.
fn migrate(db: sqlite.Db) !void {
    var st = try db.prepare("PRAGMA user_version", .{});
    const v = if (try st.step()) st.int(0) else 0;
    st.deinit();
    if (v < 1) {
        // v1: sub-agent sessions link to the session and event that spawned them
        try db.exec(
            \\BEGIN;
            \\ALTER TABLE sessions ADD COLUMN parent_session TEXT;
            \\ALTER TABLE sessions ADD COLUMN spawn_event TEXT;
            \\ALTER TABLE sessions ADD COLUMN agent TEXT;
            \\CREATE INDEX IF NOT EXISTS idx_sessions_parent ON sessions(parent_session);
            \\PRAGMA user_version = 1;
            \\COMMIT;
        );
    }
    if (v < 2) {
        // v2: file snapshots (content-addressed) for rewinding the workspace
        try db.exec(
            \\BEGIN;
            \\CREATE TABLE IF NOT EXISTS blobs (
            \\  hash TEXT PRIMARY KEY,
            \\  size INTEGER NOT NULL,
            \\  data BLOB NOT NULL
            \\);
            \\PRAGMA user_version = 2;
            \\COMMIT;
        );
    }
    if (v < 3) {
        // v3: projects a client added or removed (the rest come from session cwds)
        try db.exec(
            \\BEGIN;
            \\CREATE TABLE IF NOT EXISTS projects (
            \\  path     TEXT PRIMARY KEY,
            \\  added_ns INTEGER NOT NULL,
            \\  removed  INTEGER NOT NULL DEFAULT 0
            \\);
            \\PRAGMA user_version = 3;
            \\COMMIT;
        );
    }
    if (v < 4) {
        // v4: MCP 2026-07-28 catalog cache freshness (ttlMs) and cacheScope/auth binding
        try db.exec(
            \\BEGIN;
            \\ALTER TABLE mcp_catalog ADD COLUMN expires_ns INTEGER NOT NULL DEFAULT 0;
            \\ALTER TABLE mcp_catalog ADD COLUMN cache_scope TEXT NOT NULL DEFAULT '';
            \\ALTER TABLE mcp_catalog ADD COLUMN auth_hash TEXT NOT NULL DEFAULT '';
            \\PRAGMA user_version = 4;
            \\COMMIT;
        );
    }
    if (v < 5) {
        // v5: background jobs, so a restart can report what it interrupted
        try db.exec(
            \\BEGIN;
            \\CREATE TABLE IF NOT EXISTS jobs (
            \\  id         TEXT PRIMARY KEY,
            \\  kind       TEXT NOT NULL,
            \\  session_id TEXT NOT NULL,
            \\  summary    TEXT NOT NULL,
            \\  pid        INTEGER NOT NULL,
            \\  started_ns INTEGER NOT NULL,
            \\  ended_ns   INTEGER NOT NULL DEFAULT 0,
            \\  outcome    TEXT NOT NULL DEFAULT ''
            \\);
            \\CREATE INDEX IF NOT EXISTS idx_jobs_running ON jobs(ended_ns, started_ns);
            \\PRAGMA user_version = 5;
            \\COMMIT;
        );
    }
    if (v < 6) {
        // v6: instruction fingerprints per session, so the first turn does not
        // have to write an event just to record a baseline
        try db.exec(
            \\BEGIN;
            \\ALTER TABLE sessions ADD COLUMN instructions TEXT NOT NULL DEFAULT '';
            \\PRAGMA user_version = 6;
            \\COMMIT;
        );
    }
    if (v < 7) {
        // v7: durable prompt inbox, so a queued prompt survives a restart
        try db.exec(
            \\BEGIN;
            \\CREATE TABLE IF NOT EXISTS inbox (
            \\  id         TEXT PRIMARY KEY,
            \\  session_id TEXT NOT NULL,
            \\  client_id  TEXT NOT NULL DEFAULT '',
            \\  delivery   TEXT NOT NULL DEFAULT 'queue',
            \\  body       BLOB NOT NULL,
            \\  created_ns INTEGER NOT NULL
            \\);
            \\CREATE INDEX IF NOT EXISTS idx_inbox_session ON inbox(session_id);
            \\CREATE UNIQUE INDEX IF NOT EXISTS idx_inbox_client ON inbox(session_id, client_id) WHERE client_id <> '';
            \\PRAGMA user_version = 7;
            \\COMMIT;
        );
    }
    if (v < 8) {
        // v8: reviewable artifacts with immutable versions, comments and reviews
        try db.exec(
            \\BEGIN;
            \\CREATE TABLE IF NOT EXISTS artifacts (
            \\  id              TEXT PRIMARY KEY,
            \\  session_id      TEXT NOT NULL,
            \\  root_session_id TEXT NOT NULL,
            \\  kind            TEXT NOT NULL,
            \\  title           TEXT NOT NULL,
            \\  status          TEXT NOT NULL,
            \\  current_version INTEGER NOT NULL DEFAULT 1,
            \\  created_ns      INTEGER NOT NULL,
            \\  updated_ns      INTEGER NOT NULL
            \\);
            \\CREATE INDEX IF NOT EXISTS idx_artifacts_session ON artifacts(root_session_id, updated_ns DESC, id DESC);
            \\CREATE INDEX IF NOT EXISTS idx_artifacts_status ON artifacts(root_session_id, status);
            \\CREATE TABLE IF NOT EXISTS artifact_versions (
            \\  artifact_id  TEXT NOT NULL,
            \\  version      INTEGER NOT NULL,
            \\  content_hash TEXT NOT NULL,
            \\  media_type   TEXT NOT NULL,
            \\  size         INTEGER NOT NULL,
            \\  summary      TEXT NOT NULL DEFAULT '',
            \\  created_ns   INTEGER NOT NULL,
            \\  created_by   TEXT NOT NULL,
            \\  PRIMARY KEY (artifact_id, version)
            \\);
            \\CREATE TABLE IF NOT EXISTS artifact_comments (
            \\  id                 TEXT PRIMARY KEY,
            \\  artifact_id        TEXT NOT NULL,
            \\  version            INTEGER NOT NULL,
            \\  line_start         INTEGER NOT NULL DEFAULT 0,
            \\  line_end           INTEGER NOT NULL DEFAULT 0,
            \\  quote              TEXT NOT NULL DEFAULT '',
            \\  body               TEXT NOT NULL,
            \\  author             TEXT NOT NULL,
            \\  created_ns         INTEGER NOT NULL,
            \\  submitted_event_id TEXT NOT NULL DEFAULT ''
            \\);
            \\CREATE INDEX IF NOT EXISTS idx_artifact_comments ON artifact_comments(artifact_id, version, created_ns, id);
            \\CREATE TABLE IF NOT EXISTS artifact_reviews (
            \\  id              TEXT PRIMARY KEY,
            \\  artifact_id     TEXT NOT NULL,
            \\  version         INTEGER NOT NULL,
            \\  decision        TEXT NOT NULL,
            \\  note            TEXT NOT NULL DEFAULT '',
            \\  author          TEXT NOT NULL,
            \\  created_ns      INTEGER NOT NULL,
            \\  prompt_event_id TEXT NOT NULL DEFAULT ''
            \\);
            \\CREATE INDEX IF NOT EXISTS idx_artifact_reviews ON artifact_reviews(artifact_id, version, created_ns);
            \\PRAGMA user_version = 8;
            \\COMMIT;
        );
    }
    if (v < 9) {
        // v9: covering index for open comment counts and delivery checks
        try db.exec(
            \\BEGIN;
            \\CREATE INDEX IF NOT EXISTS idx_artifact_comments_pending ON artifact_comments(artifact_id, submitted_event_id);
            \\PRAGMA user_version = 9;
            \\COMMIT;
        );
    }
    if (v < 10) {
        // v10: archived flag and the session's last selected model/agent, so a
        // client can read them without scanning the event log
        try db.exec(
            \\BEGIN;
            \\ALTER TABLE sessions ADD COLUMN archived INTEGER NOT NULL DEFAULT 0;
            \\ALTER TABLE sessions ADD COLUMN model TEXT NOT NULL DEFAULT '';
            \\ALTER TABLE sessions ADD COLUMN agent_sel TEXT NOT NULL DEFAULT '';
            \\CREATE INDEX IF NOT EXISTS idx_sessions_archived ON sessions(archived, id DESC);
            \\PRAGMA user_version = 10;
            \\COMMIT;
        );
    }
    if (v < 11) {
        // v11: per-session effort and fast selection, and a record of pending
        // approval/question requests so a restart never drops them silently
        try db.exec(
            \\BEGIN;
            \\ALTER TABLE sessions ADD COLUMN effort TEXT NOT NULL DEFAULT '';
            \\ALTER TABLE sessions ADD COLUMN fast_sel INTEGER NOT NULL DEFAULT -1;
            \\CREATE TABLE IF NOT EXISTS pending_inputs (
            \\  id          TEXT PRIMARY KEY,
            \\  session_id  TEXT NOT NULL,
            \\  kind        TEXT NOT NULL,
            \\  update_json TEXT NOT NULL,
            \\  created_ns  INTEGER NOT NULL,
            \\  resolved_ns INTEGER NOT NULL DEFAULT 0
            \\);
            \\CREATE INDEX IF NOT EXISTS idx_pending_inputs_open ON pending_inputs(resolved_ns, created_ns);
            \\PRAGMA user_version = 11;
            \\COMMIT;
        );
    }
}

pub fn close(s: *Store) void {
    s.db.close();
}

pub fn releaseMemory(s: *Store) void {
    s.db.releaseMemory();
}

pub fn errmsg(s: *const Store) []const u8 {
    return s.db.errmsg();
}

// ---- sessions ---------------------------------------------------------------

/// Creates a session.
pub fn createSession(s: *Store, a: Allocator, cwd: []const u8, opts: SessionOptions) Error![]const u8 {
    const sid = if (opts.id) |x| try a.dupe(u8, x) else try util.newId(a, s.io, "s_");
    try s.db.run("INSERT INTO sessions(id, created_ns, head, cwd, title, parent_session, spawn_event, agent) VALUES (?, ?, ?, ?, ?, ?, ?, ?)", .{
        sid,                           util.nowNs(s.io),           nonEmpty(opts.head),  cwd, opts.title,
        nonEmpty(opts.parent_session), nonEmpty(opts.spawn_event), nonEmpty(opts.agent),
    });
    return sid;
}

const session_cols =
    \\SELECT id, created_ns, head, cwd, title,
    \\  (SELECT COUNT(*) FROM events WHERE session_id = sessions.id),
    \\  parent_session, spawn_event, agent,
    \\  COALESCE((SELECT ts_ns FROM events WHERE id = sessions.head), created_ns),
    \\  archived, model, agent_sel, effort, fast_sel
    \\FROM sessions
;

fn readSession(a: Allocator, st: *sqlite.Stmt) Allocator.Error!SessionInfo {
    return .{
        .id = try a.dupe(u8, st.text(0)),
        .created_ns = st.int(1),
        .head = try a.dupe(u8, st.text(2)),
        .cwd = try a.dupe(u8, st.text(3)),
        .title = try a.dupe(u8, st.text(4)),
        .n_events = st.int(5),
        .parent_session = try a.dupe(u8, st.text(6)),
        .spawn_event = try a.dupe(u8, st.text(7)),
        .agent = try a.dupe(u8, st.text(8)),
        .updated_ns = st.int(9),
        .archived = st.int(10) != 0,
        .model = try a.dupe(u8, st.text(11)),
        .agent_sel = try a.dupe(u8, st.text(12)),
        .effort = try a.dupe(u8, st.text(13)),
        .fast = if (st.int(14) < 0) null else st.int(14) != 0,
    };
}

/// Looks a session up by exact id first (O(log N) PK lookup), then by prefix
/// or suffix. The UI shows the last 8 characters as `oi -s <short>`.
pub fn getSession(s: *Store, a: Allocator, id: []const u8) Error!?SessionInfo {
    if (id.len == 0) return null;
    {
        var st = try s.db.prepare(session_cols ++ " WHERE id = ?", .{id});
        defer st.deinit();
        if (try st.step()) return try readSession(a, &st);
    }
    var like_buf: [130]u8 = undefined;
    const by_prefix = std.fmt.bufPrint(&like_buf, "{s}%", .{id}) catch return null;
    var st = try s.db.prepare(session_cols ++ " WHERE id LIKE ? ORDER BY id DESC LIMIT 1", .{by_prefix});
    defer st.deinit();
    if (try st.step()) return try readSession(a, &st);
    const by_suffix = std.fmt.bufPrint(&like_buf, "%{s}", .{id}) catch return null;
    var sfx = try s.db.prepare(session_cols ++ " WHERE id LIKE ? ORDER BY id DESC LIMIT 1", .{by_suffix});
    defer sfx.deinit();
    if (!try sfx.step()) return null;
    return try readSession(a, &sfx);
}

pub const SessionHead = struct {
    id: []const u8,
    head: []const u8,
};

/// Fast O(log N) lookup of a session's id and head (no correlated COUNT(*) subquery).
/// Accepts the full id, a prefix or the 8-character suffix the UI prints.
pub fn getSessionHead(s: *Store, a: Allocator, id: []const u8) Error!?SessionHead {
    if (id.len == 0) return null;
    {
        var st = try s.db.prepare("SELECT id, head FROM sessions WHERE id = ?", .{id});
        defer st.deinit();
        if (try st.step()) {
            return .{ .id = try a.dupe(u8, st.text(0)), .head = try a.dupe(u8, st.text(1)) };
        }
    }
    var like_buf: [130]u8 = undefined;
    const by_prefix = std.fmt.bufPrint(&like_buf, "{s}%", .{id}) catch return null;
    var st = try s.db.prepare("SELECT id, head FROM sessions WHERE id LIKE ? ORDER BY id DESC LIMIT 1", .{by_prefix});
    defer st.deinit();
    if (try st.step()) {
        return .{ .id = try a.dupe(u8, st.text(0)), .head = try a.dupe(u8, st.text(1)) };
    }
    const by_suffix = std.fmt.bufPrint(&like_buf, "%{s}", .{id}) catch return null;
    var sfx = try s.db.prepare("SELECT id, head FROM sessions WHERE id LIKE ? ORDER BY id DESC LIMIT 1", .{by_suffix});
    defer sfx.deinit();
    if (!try sfx.step()) return null;
    return .{ .id = try a.dupe(u8, sfx.text(0)), .head = try a.dupe(u8, sfx.text(1)) };
}

/// Most recent root sessions first (sub-agent sessions are listed under
/// their parent: `children`).
pub fn listSessions(s: *Store, a: Allocator, limit: usize) Error![]SessionInfo {
    var out: std.ArrayList(SessionInfo) = .empty;
    var st = try s.db.prepare(session_cols ++ " WHERE parent_session IS NULL AND archived = 0 ORDER BY id DESC LIMIT ?", .{limit});
    defer st.deinit();
    while (try st.step()) try out.append(a, try readSession(a, &st));
    return out.toOwnedSlice(a);
}

/// Root sessions in one working directory, newest first.
pub fn listSessionsIn(s: *Store, a: Allocator, cwd: []const u8, limit: usize) Error![]SessionInfo {
    var out: std.ArrayList(SessionInfo) = .empty;
    var st = try s.db.prepare(session_cols ++ " WHERE parent_session IS NULL AND archived = 0 AND cwd = ? ORDER BY id DESC LIMIT ?", .{ cwd, limit });
    defer st.deinit();
    while (try st.step()) try out.append(a, try readSession(a, &st));
    return out.toOwnedSlice(a);
}

test "archive, search and selection helpers" {
    var threaded: Io.Threaded = .init(std.testing.allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var msg: [256]u8 = undefined;
    var s = try Store.open(io, ":memory:", &msg);
    defer s.close();
    _ = try s.createSession(a, "/w", .{ .id = "s_0003" });
    _ = try s.createSession(a, "/w", .{ .id = "s_0002" });
    _ = try s.createSession(a, "/w", .{ .id = "s_0001" });
    try std.testing.expect(s.renameSession("s_0002", "Fix the build"));
    try std.testing.expect(s.renameSession("s_0001", "Another fix"));
    try std.testing.expectEqual(@as(usize, 2), (try s.searchSessions(a, "fix", 10)).len);
    try std.testing.expectEqual(@as(usize, 0), (try s.searchSessions(a, "nothing", 10)).len);
    try std.testing.expect(s.setArchived("s_0002", true));
    try std.testing.expectEqual(@as(usize, 1), (try s.searchSessions(a, "fix", 10)).len);
    try std.testing.expectEqual(@as(usize, 1), (try s.listSessionsArchived(a, 10)).len);
    try std.testing.expect(s.setSessionModel("s_0001", "anthropic/claude-opus-5-5"));
    try std.testing.expect(s.setSessionAgent("s_0001", "explore"));
    try std.testing.expect(s.setSessionEffort("s_0001", "high", true));
    const info = (try s.getSession(a, "s_0001")).?;
    try std.testing.expectEqualStrings("anthropic/claude-opus-5-5", info.model);
    try std.testing.expectEqualStrings("explore", info.agent_sel);
    try std.testing.expectEqualStrings("high", info.effort);
    try std.testing.expectEqual(@as(?bool, true), info.fast);
    try std.testing.expect(s.setArchived("s_0002", false));
    try std.testing.expectEqual(@as(usize, 2), (try s.searchSessions(a, "fix", 10)).len);
}

test "sessions page by cursor, newer first" {
    var threaded: Io.Threaded = .init(std.testing.allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var msg: [256]u8 = undefined;
    var s = try Store.open(io, ":memory:", &msg);
    defer s.close();
    // Explicit ids keep the order deterministic: a newer id sorts first.
    _ = try s.createSession(a, "/w", .{ .id = "s_0003" });
    _ = try s.createSession(a, "/w", .{ .id = "s_0002" });
    _ = try s.createSession(a, "/other", .{ .id = "s_0001" });
    const first = try s.listSessionsBefore(a, "", 2);
    try std.testing.expectEqual(@as(usize, 2), first.len);
    try std.testing.expectEqualStrings("s_0003", first[0].id);
    try std.testing.expectEqualStrings("s_0002", first[1].id);
    const second = try s.listSessionsBefore(a, first[1].id, 2);
    try std.testing.expectEqual(@as(usize, 1), second.len);
    try std.testing.expectEqualStrings("s_0001", second[0].id);
    const in_w = try s.listSessionsInBefore(a, "/w", "s_0003", 2);
    try std.testing.expectEqual(@as(usize, 1), in_w.len);
    try std.testing.expectEqualStrings("s_0002", in_w[0].id);
}

/// Root sessions older than `before` (exclusive), newest first. An empty
/// `before` starts at the newest session. Session ids begin with a timestamp,
/// so id order is newest first and a keyset cursor needs no extra column.
pub fn listSessionsBefore(s: *Store, a: Allocator, before: []const u8, limit: usize) Error![]SessionInfo {
    if (before.len == 0) return s.listSessions(a, limit);
    var out: std.ArrayList(SessionInfo) = .empty;
    var st = try s.db.prepare(session_cols ++ " WHERE parent_session IS NULL AND archived = 0 AND id < ? ORDER BY id DESC LIMIT ?", .{ before, limit });
    defer st.deinit();
    while (try st.step()) try out.append(a, try readSession(a, &st));
    return out.toOwnedSlice(a);
}

/// Root sessions in one directory older than `before` (exclusive), newest first.
pub fn listSessionsInBefore(s: *Store, a: Allocator, cwd: []const u8, before: []const u8, limit: usize) Error![]SessionInfo {
    if (before.len == 0) return s.listSessionsIn(a, cwd, limit);
    var out: std.ArrayList(SessionInfo) = .empty;
    var st = try s.db.prepare(session_cols ++ " WHERE parent_session IS NULL AND archived = 0 AND cwd = ? AND id < ? ORDER BY id DESC LIMIT ?", .{ cwd, before, limit });
    defer st.deinit();
    while (try st.step()) try out.append(a, try readSession(a, &st));
    return out.toOwnedSlice(a);
}

/// Root sessions whose title matches `q` (case-insensitive substring). An
/// empty query lists the newest sessions. Used by the session search API.
pub fn searchSessions(s: *Store, a: Allocator, q: []const u8, limit: usize) Error![]SessionInfo {
    return s.searchSessionsBefore(a, q, "", limit);
}

/// Title search with a keyset cursor: matches older than `before`, newest first.
pub fn searchSessionsBefore(s: *Store, a: Allocator, q: []const u8, before: []const u8, limit: usize) Error![]SessionInfo {
    if (q.len == 0) return s.listSessionsBefore(a, before, limit);
    var out: std.ArrayList(SessionInfo) = .empty;
    var pat_buf: [256]u8 = undefined;
    const pat = std.fmt.bufPrint(&pat_buf, "%{s}%", .{q}) catch return s.listSessionsBefore(a, before, limit);
    if (before.len == 0) {
        var st = try s.db.prepare(session_cols ++ " WHERE parent_session IS NULL AND archived = 0 AND title LIKE ? ORDER BY id DESC LIMIT ?", .{ pat, limit });
        defer st.deinit();
        while (try st.step()) try out.append(a, try readSession(a, &st));
    } else {
        var st = try s.db.prepare(session_cols ++ " WHERE parent_session IS NULL AND archived = 0 AND title LIKE ? AND id < ? ORDER BY id DESC LIMIT ?", .{ pat, before, limit });
        defer st.deinit();
        while (try st.step()) try out.append(a, try readSession(a, &st));
    }
    return out.toOwnedSlice(a);
}

/// Lists one page of archived root sessions, newest first.
pub fn listSessionsArchived(s: *Store, a: Allocator, limit: usize) Error![]SessionInfo {
    return s.listSessionsArchivedBefore(a, "", limit);
}

/// Archived root sessions older than `before` (exclusive), newest first.
pub fn listSessionsArchivedBefore(s: *Store, a: Allocator, before: []const u8, limit: usize) Error![]SessionInfo {
    var out: std.ArrayList(SessionInfo) = .empty;
    if (before.len == 0) {
        var st = try s.db.prepare(session_cols ++ " WHERE parent_session IS NULL AND archived = 1 ORDER BY id DESC LIMIT ?", .{limit});
        defer st.deinit();
        while (try st.step()) try out.append(a, try readSession(a, &st));
    } else {
        var st = try s.db.prepare(session_cols ++ " WHERE parent_session IS NULL AND archived = 1 AND id < ? ORDER BY id DESC LIMIT ?", .{ before, limit });
        defer st.deinit();
        while (try st.step()) try out.append(a, try readSession(a, &st));
    }
    return out.toOwnedSlice(a);
}

/// Archives or unarchives a session. Returns false when no such session exists.
pub fn setArchived(s: *Store, sid: []const u8, archived: bool) bool {
    s.db.run("UPDATE sessions SET archived = ? WHERE id = ?", .{ @as(i64, if (archived) 1 else 0), sid }) catch return false;
    return s.db.changes() > 0;
}

/// Records the session's selected model. Returns false if the session is missing.
pub fn setSessionModel(s: *Store, sid: []const u8, model: []const u8) bool {
    s.db.run("UPDATE sessions SET model = ? WHERE id = ?", .{ model, sid }) catch return false;
    return s.db.changes() > 0;
}

/// Records the session's selected agent profile ("" resets to the root default).
pub fn setSessionAgent(s: *Store, sid: []const u8, agent: []const u8) bool {
    s.db.run("UPDATE sessions SET agent_sel = ? WHERE id = ?", .{ agent, sid }) catch return false;
    return s.db.changes() > 0;
}

/// Records the session's selected reasoning effort and fast mode (null = unset).
pub fn setSessionEffort(s: *Store, sid: []const u8, effort: []const u8, fast: ?bool) bool {
    const fast_int: i64 = if (fast) |f| (if (f) 1 else 0) else -1;
    s.db.run("UPDATE sessions SET effort = ?, fast_sel = ? WHERE id = ?", .{ effort, fast_int, sid }) catch return false;
    return s.db.changes() > 0;
}

/// One approval or question request that was waiting for a client.
pub const PendingInput = struct {
    id: []const u8,
    session_id: []const u8,
    kind: []const u8,
    update_json: []const u8,
    created_ns: i64,
};

/// Records a waiting approval or question, so a crash leaves a row behind.
pub fn pendingAdd(s: *Store, id: []const u8, sid: []const u8, kind: []const u8, update_json: []const u8, now_ns: i64) Error!void {
    try s.db.run(
        "INSERT INTO pending_inputs(id, session_id, kind, update_json, created_ns) VALUES (?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET session_id = excluded.session_id, kind = excluded.kind, update_json = excluded.update_json, created_ns = excluded.created_ns, resolved_ns = 0",
        .{ id, sid, kind, update_json, now_ns },
    );
}

/// Marks a pending request answered or cancelled. Best effort: the in-memory
/// answer still goes through when the durable mark fails.
pub fn pendingResolve(s: *Store, id: []const u8) void {
    s.db.run("UPDATE pending_inputs SET resolved_ns = ? WHERE id = ? AND resolved_ns = 0", .{ util.nowNs(s.io), id }) catch {};
}

/// Pending requests left open by an earlier process, oldest first.
pub fn pendingOpen(s: *Store, a: Allocator) Error![]PendingInput {
    var out: std.ArrayList(PendingInput) = .empty;
    var st = try s.db.prepare(
        "SELECT id, session_id, kind, update_json, created_ns FROM pending_inputs WHERE resolved_ns = 0 ORDER BY created_ns, id",
        .{},
    );
    defer st.deinit();
    while (try st.step()) try out.append(a, .{
        .id = try a.dupe(u8, st.text(0)),
        .session_id = try a.dupe(u8, st.text(1)),
        .kind = try a.dupe(u8, st.text(2)),
        .update_json = try a.dupe(u8, st.text(3)),
        .created_ns = st.int(4),
    });
    return out.toOwnedSlice(a);
}

// ---- projects ---------------------------------------------------------------

pub const Project = struct {
    /// The working directory.
    path: []const u8,
    /// Root sessions in it.
    sessions: i64,
    /// The newest session's start, or when the project was added.
    last_ns: i64,
};

/// Projects: every directory root sessions ran in plus the ones added
/// explicitly, minus the removed ones; most recently used first.
pub fn listProjects(s: *Store, a: Allocator) Error![]Project {
    var out: std.ArrayList(Project) = .empty;
    var st = try s.db.prepare(
        \\WITH used AS (
        \\  SELECT cwd AS path, COUNT(*) AS n, MAX(created_ns) AS last FROM sessions
        \\  WHERE parent_session IS NULL GROUP BY cwd
        \\)
        \\SELECT p.path, COALESCE(u.n, 0), MAX(COALESCE(u.last, 0), p.added_ns) FROM projects p
        \\  LEFT JOIN used u ON u.path = p.path WHERE p.removed = 0
        \\UNION ALL
        \\SELECT u.path, u.n, u.last FROM used u WHERE u.path NOT IN (SELECT path FROM projects)
        \\ORDER BY 3 DESC
    , .{});
    defer st.deinit();
    while (try st.step()) try out.append(a, .{ .path = try a.dupe(u8, st.text(0)), .sessions = st.int(1), .last_ns = st.int(2) });
    return out.toOwnedSlice(a);
}

/// Adds a project (or brings a removed one back).
pub fn addProject(s: *Store, dir: []const u8) Error!void {
    try s.db.run("INSERT INTO projects(path, added_ns, removed) VALUES (?, ?, 0) ON CONFLICT(path) DO UPDATE SET removed = 0, added_ns = excluded.added_ns", .{ dir, util.nowNs(s.io) });
}

/// Hides a project from the list; its sessions are kept.
pub fn removeProject(s: *Store, dir: []const u8) Error!void {
    try s.db.run("INSERT INTO projects(path, added_ns, removed) VALUES (?, ?, 1) ON CONFLICT(path) DO UPDATE SET removed = 1", .{ dir, util.nowNs(s.io) });
}

/// The sub-agent sessions a session spawned, oldest first.
pub fn children(s: *Store, a: Allocator, sid: []const u8) Error![]SessionInfo {
    var out: std.ArrayList(SessionInfo) = .empty;
    var st = try s.db.prepare(session_cols ++ " WHERE parent_session = ? ORDER BY id", .{sid});
    defer st.deinit();
    while (try st.step()) try out.append(a, try readSession(a, &st));
    return out.toOwnedSlice(a);
}

/// Every descendant of a session (depth-first, oldest first).
pub fn descendants(s: *Store, a: Allocator, sid: []const u8) Error![]SessionInfo {
    var out: std.ArrayList(SessionInfo) = .empty;
    try s.collect(a, sid, &out);
    return out.toOwnedSlice(a);
}

/// Sets the title whatever it was; `PATCH /v1/sessions/{id}` uses this.
pub fn renameSession(s: *Store, sid: []const u8, title: []const u8) bool {
    s.db.run("UPDATE sessions SET title = ? WHERE id = ?", .{ title, sid }) catch return false;
    return s.db.changes() > 0;
}

/// Repoints a session and the descendants that shared its cwd; returns how many
/// sessions moved. Descendants already in another directory (a worktree
/// checkout) keep theirs.
pub fn moveSession(s: *Store, a: Allocator, sid: []const u8, cwd: []const u8) Error!usize {
    const info = (try s.getSession(a, sid)) orelse return 0;
    const old = info.cwd;
    const kids = try s.descendants(a, sid);
    var moved: usize = 0;
    try s.db.exec("BEGIN IMMEDIATE");
    errdefer s.db.exec("ROLLBACK") catch {};
    s.db.run("UPDATE sessions SET cwd = ? WHERE id = ?", .{ cwd, sid }) catch return error.Sqlite;
    moved += 1;
    for (kids) |k| {
        if (!std.mem.eql(u8, k.cwd, old)) continue;
        s.db.run("UPDATE sessions SET cwd = ? WHERE id = ?", .{ cwd, k.id }) catch return error.Sqlite;
        moved += 1;
    }
    try s.db.exec("COMMIT");
    return moved;
}

/// Copies the root-to-`event_id` history into a new root session and returns
/// its id. A copy, not a shared prefix: `deleteSession` and `exportSession` own
/// a session's events, so two sessions must not share rows. `keep_from` inside
/// a copied compaction is remapped to the copy.
pub fn forkSession(s: *Store, a: Allocator, src_sid: []const u8, event_id: []const u8, title: []const u8) Error![]const u8 {
    const info = (try s.getSession(a, src_sid)) orelse return error.NotFound;
    const src = try s.path(a, info.head);
    var end: ?usize = null;
    for (src, 0..) |ev, i| {
        if (std.mem.eql(u8, ev.id, event_id)) {
            end = i;
            break;
        }
    }
    const last = end orelse return error.NotFound;

    var token: [8]u8 = undefined;
    s.io.random(&token);
    const ids = try a.alloc([]const u8, last + 1);
    for (ids, 0..) |*slot, i| {
        slot.* = try std.fmt.allocPrint(a, "e_{s}{x:0>8}", .{ std.fmt.bytesToHex(token, .lower), i });
    }
    var map: std.StringHashMapUnmanaged([]const u8) = .empty;
    defer map.deinit(a);
    for (src[0 .. last + 1], 0..) |ev, i| try map.put(a, ev.id, ids[i]);

    const new_sid = try util.newId(a, s.io, "s_");
    try s.db.exec("BEGIN IMMEDIATE");
    errdefer s.db.exec("ROLLBACK") catch {};
    var head: []const u8 = "";
    for (src[0 .. last + 1], 0..) |ev, i| {
        var payload: []const u8 = ev.payload;
        if (std.mem.eql(u8, ev.kind, "compaction")) {
            if (json.parseOrNull(a, ev.payload)) |parsed| {
                var v = parsed;
                const from = json.str(v, "keep_from");
                if (map.get(from)) |to| {
                    v.object.put(a, "keep_from", .{ .string = to }) catch return error.OutOfMemory;
                    payload = json.stringify(a, v) catch return error.OutOfMemory;
                }
            }
        }
        try s.insertRaw(.{
            .id = ids[i],
            .parent_id = if (i == 0) "" else ids[i - 1],
            .session_id = new_sid,
            .ts_ns = ev.ts_ns,
            .kind = ev.kind,
            .plugin_id = ev.plugin_id,
            .tokens_in = ev.tokens_in,
            .tokens_out = ev.tokens_out,
            .tainted = ev.tainted,
            .payload = payload,
        });
        head = ids[i];
    }
    _ = try s.createSession(a, info.cwd, .{ .id = new_sid, .head = head, .title = title });
    try s.db.exec("COMMIT");
    return new_sid;
}

/// Deletes a session, its descendants and all their events. Returns how many
/// sessions were removed. Blobs stay: they are content addressed and may be
/// referenced by another session.
pub fn deleteSession(s: *Store, a: Allocator, sid: []const u8) Error!usize {
    const kids = try s.descendants(a, sid);
    var removed: usize = 0;
    // artifacts belong to the conversation root; remove their rows with it
    // (content files stay: they are content addressed and may be shared)
    const cleanup = [_][]const u8{
        "DELETE FROM artifact_comments WHERE artifact_id IN (SELECT id FROM artifacts WHERE root_session_id = ?)",
        "DELETE FROM artifact_reviews WHERE artifact_id IN (SELECT id FROM artifacts WHERE root_session_id = ?)",
        "DELETE FROM artifact_versions WHERE artifact_id IN (SELECT id FROM artifacts WHERE root_session_id = ?)",
        "DELETE FROM artifacts WHERE root_session_id = ?",
    };
    for (cleanup) |sql| s.db.run(sql, .{sid}) catch {};
    // deepest first, so no parent is removed while a child still points at it
    var i = kids.len;
    while (i > 0) {
        i -= 1;
        const child = kids[i];
        s.db.run("DELETE FROM events WHERE session_id = ?", .{child.id}) catch return error.Sqlite;
        s.db.run("DELETE FROM sessions WHERE id = ?", .{child.id}) catch return error.Sqlite;
        removed += 1;
    }
    s.db.run("DELETE FROM events WHERE session_id = ?", .{sid}) catch return error.Sqlite;
    s.db.run("DELETE FROM sessions WHERE id = ?", .{sid}) catch return error.Sqlite;
    if (s.db.changes() > 0) removed += 1;
    return removed;
}

fn collect(s: *Store, a: Allocator, sid: []const u8, out: *std.ArrayList(SessionInfo)) Error!void {
    for (try s.children(a, sid)) |c| {
        try out.append(a, c);
        try s.collect(a, c.id, out);
    }
}

/// Sets the title of an untitled session (the first prompt names it).
/// False when it already had one.
pub fn setTitle(s: *Store, sid: []const u8, title: []const u8) bool {
    s.db.run("UPDATE sessions SET title = ? WHERE id = ? AND title = ''", .{ title, sid }) catch return false;
    return s.db.changes() > 0;
}

/// Replaces the title only while it is still `old` (a generated title
/// never overwrites one that changed meanwhile).
pub fn replaceTitle(s: *Store, sid: []const u8, old: []const u8, title: []const u8) bool {
    s.db.run("UPDATE sessions SET title = ? WHERE id = ? AND title = ?", .{ title, sid, old }) catch return false;
    return s.db.changes() > 0;
}

pub const SetHeadError = Error || error{NotInSession};

/// Moves the head; "" clears it (the next append starts a new root).
pub fn setHead(s: *Store, sid: []const u8, head: []const u8) SetHeadError!void {
    if (head.len > 0) {
        if (head.len < 4) return error.NotInSession;
        var st = try s.db.prepare("SELECT session_id FROM events WHERE id = ?", .{head});
        defer st.deinit();
        if (try st.step()) {
            if (!std.mem.eql(u8, st.text(0), sid)) return error.NotInSession;
        } else {
            // Fall back to prefix/suffix match without loading the payload BLOB.
            var b1: [128]u8 = undefined;
            var b2: [128]u8 = undefined;
            const prefix = std.fmt.bufPrint(&b1, "{s}%", .{head}) catch return error.NotInSession;
            const suffix = std.fmt.bufPrint(&b2, "%{s}", .{head}) catch return error.NotInSession;
            var st2 = try s.db.prepare("SELECT session_id FROM events WHERE id LIKE ? OR id LIKE ? ORDER BY id DESC LIMIT 1", .{ prefix, suffix });
            defer st2.deinit();
            if (!try st2.step()) return error.NotInSession;
            if (!std.mem.eql(u8, st2.text(0), sid)) return error.NotInSession;
        }
    }
    try s.db.run("UPDATE sessions SET head = ? WHERE id = ?", .{ if (head.len > 0) head else null, sid });
}

// ---- events -----------------------------------------------------------------

/// Appends an event as a child of the session head and advances the head,
/// atomically. Returns the new event (strings in `a`).
pub fn append(s: *Store, a: Allocator, sid: []const u8, kind: []const u8, payload: []const u8, opts: AppendOptions) Error!Event {
    const info = (try s.getSessionHead(a, sid)) orelse return error.NotFound;
    const ev: Event = .{
        .id = try util.newId(a, s.io, "e_"),
        .parent_id = info.head,
        .session_id = info.id,
        .ts_ns = util.nowNs(s.io),
        .kind = kind,
        .plugin_id = opts.plugin_id,
        .tokens_in = opts.tokens_in,
        .tokens_out = opts.tokens_out,
        .tainted = opts.tainted,
        .payload = payload,
    };
    try s.db.exec("BEGIN IMMEDIATE");
    errdefer s.db.exec("ROLLBACK") catch {};
    try s.insertEvent(ev, .plain);
    try s.db.run("UPDATE sessions SET head = ? WHERE id = ?", .{ ev.id, ev.session_id });
    try s.db.exec("COMMIT");
    return ev;
}

/// Inserts an event verbatim (checkpoint import); does not touch the head.
pub fn insertRaw(s: *Store, ev: Event) Error!void {
    try s.insertEvent(ev, .or_ignore);
}

fn insertEvent(s: *Store, ev: Event, comptime mode: enum { plain, or_ignore }) Error!void {
    const verb = if (mode == .or_ignore) "INSERT OR IGNORE" else "INSERT";
    try s.db.run(verb ++
        \\ INTO events(id, parent_id, session_id, ts_ns, kind, plugin_id, tokens_in, tokens_out, tainted, payload)
        \\ VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    , .{
        ev.id,                  nonEmpty(ev.parent_id), ev.session_id, ev.ts_ns,   ev.kind,
        nonEmpty(ev.plugin_id), ev.tokens_in,           ev.tokens_out, ev.tainted, sqlite.Blob{ .bytes = ev.payload },
    });
}

fn nonEmpty(x: []const u8) ?[]const u8 {
    return if (x.len > 0) x else null;
}

const event_cols = "id, parent_id, session_id, ts_ns, kind, plugin_id, tokens_in, tokens_out, tainted, payload";

fn readEvent(a: Allocator, st: *sqlite.Stmt) Allocator.Error!Event {
    return .{
        .id = try a.dupe(u8, st.text(0)),
        .parent_id = try a.dupe(u8, st.text(1)),
        .session_id = try a.dupe(u8, st.text(2)),
        .ts_ns = st.int(3),
        .kind = try a.dupe(u8, st.text(4)),
        .plugin_id = try a.dupe(u8, st.text(5)),
        .tokens_in = st.int(6),
        .tokens_out = st.int(7),
        .tainted = st.int(8) != 0,
        .payload = try a.dupe(u8, st.blob(9)),
    };
}

/// The newest event of one kind in a session, or null. `/undo` uses it to find
/// the message to take back.
pub fn lastEventOfKind(s: *Store, a: Allocator, sid: []const u8, kind: []const u8) Error!?Event {
    if (sid.len == 0 or kind.len == 0) return null;
    var st = try s.db.prepare("SELECT " ++ event_cols ++ " FROM events WHERE session_id = ? AND kind = ? ORDER BY id DESC LIMIT 1", .{ sid, kind });
    defer st.deinit();
    if (!try st.step()) return null;
    return try readEvent(a, &st);
}

/// Accepts a full id (O(log N) PK lookup), an id prefix, or the short (random suffix) form shown by `oi log`.
pub fn getEvent(s: *Store, a: Allocator, id: []const u8) Error!?Event {
    if (id.len < 4) return null;
    {
        var st = try s.db.prepare("SELECT " ++ event_cols ++ " FROM events WHERE id = ?", .{id});
        defer st.deinit();
        if (try st.step()) return try readEvent(a, &st);
    }
    var b1: [128]u8 = undefined;
    var b2: [128]u8 = undefined;
    const prefix = std.fmt.bufPrint(&b1, "{s}%", .{id}) catch return null;
    const suffix = std.fmt.bufPrint(&b2, "%{s}", .{id}) catch return null;
    var st = try s.db.prepare("SELECT " ++ event_cols ++ " FROM events WHERE id LIKE ? OR id LIKE ? ORDER BY id DESC LIMIT 1", .{ prefix, suffix });
    defer st.deinit();
    if (!try st.step()) return null;
    return try readEvent(a, &st);
}

/// Fast O(log N) lookup of an event's timestamp without reading its payload BLOB.
pub fn eventTimestamp(s: *Store, id: []const u8) Error!?i64 {
    if (id.len == 0) return null;
    var st = try s.db.prepare("SELECT ts_ns FROM events WHERE id = ?", .{id});
    defer st.deinit();
    if (!try st.step()) return null;
    return st.int(0);
}

/// Fast check: true when a session's head event has a parent (> 1 event on path).
pub fn headHasParent(s: *Store, sid: []const u8) Error!bool {
    var st = try s.db.prepare(
        \\SELECT e.parent_id IS NOT NULL FROM sessions s JOIN events e ON e.id = s.head WHERE s.id = ?
    , .{sid});
    defer st.deinit();
    if (!try st.step()) return false;
    return st.int(0) != 0;
}

/// Returns the most recent event of `kind` along a session's head path without
/// loading the entire conversation history into RAM.
pub fn latestEventOnHeadPath(s: *Store, a: Allocator, sid: []const u8, kind: []const u8) Error!?Event {
    var st = try s.db.prepare(
        \\WITH RECURSIVE path(id, depth) AS (
        \\  SELECT head, 0 FROM sessions WHERE id = ? AND head IS NOT NULL
        \\  UNION ALL
        \\  SELECT e.parent_id, p.depth + 1 FROM events e JOIN path p ON e.id = p.id WHERE e.parent_id IS NOT NULL
        \\) SELECT
    ++ " " ++ event_cols ++ " FROM events JOIN path USING(id) WHERE events.kind = ? ORDER BY path.depth ASC LIMIT 1", .{ sid, kind });
    defer st.deinit();
    if (!try st.step()) return null;
    return try readEvent(a, &st);
}

/// Root-to-leaf path ending at `leaf`: the conversation as the model sees it.
pub fn path(s: *Store, a: Allocator, leaf: []const u8) Error![]Event {
    if (leaf.len == 0) return &.{};
    var st = try s.db.prepare(
        \\WITH RECURSIVE path(id, depth) AS (
        \\  SELECT id, 0 FROM events WHERE id = ?
        \\  UNION ALL
        \\  SELECT e.parent_id, p.depth + 1 FROM events e JOIN path p ON e.id = p.id WHERE e.parent_id IS NOT NULL
        \\) SELECT
    ++ " " ++ event_cols ++ " FROM events JOIN path USING(id) ORDER BY path.depth DESC", .{leaf});
    defer st.deinit();
    var out: std.ArrayList(Event) = .empty;
    while (try st.step()) try out.append(a, try readEvent(a, &st));
    return out.toOwnedSlice(a);
}

/// The path to a session's head.
pub fn headPath(s: *Store, a: Allocator, sid: []const u8) Error![]Event {
    const info = (try s.getSessionHead(a, sid)) orelse return &.{};
    return s.path(a, info.head);
}

/// Every event of a session (the whole tree), in creation order.
pub fn allEvents(s: *Store, a: Allocator, sid: []const u8) Error![]Event {
    var st = try s.db.prepare("SELECT " ++ event_cols ++ " FROM events WHERE session_id = ? ORDER BY id", .{sid});
    defer st.deinit();
    var out: std.ArrayList(Event) = .empty;
    while (try st.step()) try out.append(a, try readEvent(a, &st));
    return out.toOwnedSlice(a);
}

// ---- blobs ----------------------------------------------------------------------
// File contents saved before and after write/edit calls, keyed by SHA-256,
// so a rewind can put the workspace back as it was.

/// Hex SHA-256 of `data`.
pub fn hashOf(data: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

/// Stores `data` (deduplicated); returns its hash.
pub fn putBlob(s: *Store, data: []const u8) Error![64]u8 {
    const h = hashOf(data);
    try s.db.run("INSERT OR IGNORE INTO blobs(hash, size, data) VALUES (?, ?, ?)", .{ @as([]const u8, &h), @as(i64, @intCast(data.len)), sqlite.Blob{ .bytes = data } });
    return h;
}

pub fn getBlob(s: *Store, a: Allocator, hash: []const u8) Error!?[]const u8 {
    var st = try s.db.prepare("SELECT data FROM blobs WHERE hash = ?", .{hash});
    defer st.deinit();
    if (!try st.step()) return null;
    return try a.dupe(u8, st.blob(0));
}

// ---- MCP catalog cache --------------------------------------------------------

pub const CatalogRow = struct {
    server: []const u8,
    name: []const u8,
    description: []const u8,
    schema: []const u8,
};

pub const CatalogMeta = struct {
    /// Unix nanoseconds when the cached catalog becomes stale (0 = no explicit TTL).
    expires_ns: i64 = 0,
    /// "public", "private", or "" (legacy).
    cache_scope: []const u8 = "",
    /// Digest of the authorization context when `cache_scope` is "private".
    auth_hash: []const u8 = "",
};

/// O(1) primary-key lookup of a single cached MCP tool schema.
pub fn catalogGetOne(s: *Store, a: Allocator, server: []const u8, name: []const u8) Error!?CatalogRow {
    var st = try s.db.prepare("SELECT server, name, description, schema FROM mcp_catalog WHERE server = ? AND name = ?", .{ server, name });
    defer st.deinit();
    if (!try st.step()) return null;
    return .{
        .server = try a.dupe(u8, st.text(0)),
        .name = try a.dupe(u8, st.text(1)),
        .description = try a.dupe(u8, st.text(2)),
        .schema = try a.dupe(u8, st.text(3)),
    };
}

pub fn catalogGet(s: *Store, a: Allocator, server: []const u8) Error![]CatalogRow {
    var st = try s.db.prepare("SELECT server, name, description, schema FROM mcp_catalog WHERE server = ? ORDER BY name", .{server});
    defer st.deinit();
    var out: std.ArrayList(CatalogRow) = .empty;
    while (try st.step()) try out.append(a, .{
        .server = try a.dupe(u8, st.text(0)),
        .name = try a.dupe(u8, st.text(1)),
        .description = try a.dupe(u8, st.text(2)),
        .schema = try a.dupe(u8, st.text(3)),
    });
    return out.toOwnedSlice(a);
}

/// True when `server` has a cached catalog that is still fresh for `auth_hash`.
/// Rows with `expires_ns == 0` come from legacy servers without `ttlMs` and
/// stay fresh until invalidated; private rows are only fresh for the same
/// authorization context.
pub fn catalogFresh(s: *Store, server: []const u8, auth_hash: []const u8) Error!bool {
    var st = try s.db.prepare("SELECT expires_ns, cache_scope, auth_hash FROM mcp_catalog WHERE server = ? LIMIT 1", .{server});
    defer st.deinit();
    if (!try st.step()) return false;
    const expires_ns = st.int(0);
    const scope = st.text(1);
    const stored_auth = st.text(2);
    if (std.mem.eql(u8, scope, "private") and !std.mem.eql(u8, stored_auth, auth_hash)) return false;
    if (expires_ns > 0 and util.nowNs(s.io) >= expires_ns) return false;
    return true;
}

pub fn catalogPut(s: *Store, server: []const u8, rows: []const CatalogRow) Error!void {
    return s.catalogPutWithMeta(server, rows, .{});
}

pub fn catalogPutWithMeta(s: *Store, server: []const u8, rows: []const CatalogRow, meta: CatalogMeta) Error!void {
    try s.db.exec("BEGIN");
    errdefer s.db.exec("ROLLBACK") catch {};
    try s.db.run("DELETE FROM mcp_catalog WHERE server = ?", .{server});
    const ts = util.nowNs(s.io);
    const auth = if (std.mem.eql(u8, meta.cache_scope, "private")) meta.auth_hash else "";
    for (rows) |r| {
        try s.db.run(
            "INSERT OR REPLACE INTO mcp_catalog(server, name, description, schema, fetched_ns, expires_ns, cache_scope, auth_hash) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            .{ server, r.name, r.description, r.schema, ts, meta.expires_ns, meta.cache_scope, auth },
        );
    }
    try s.db.exec("COMMIT");
}

test "append, path, rewind" {
    var threaded: Io.Threaded = .init(std.testing.allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var msg: [256]u8 = undefined;
    var s = try Store.open(io, ":memory:", &msg);
    defer s.close();
    const sid = try s.createSession(a, "/w", .{});
    const e1 = try s.append(a, sid, "user", "{\"text\":\"a\"}", .{});
    _ = try s.append(a, sid, "assistant", "{}", .{});
    try std.testing.expectEqual(@as(usize, 2), (try s.headPath(a, sid)).len);
    try s.setHead(sid, e1.id);
    _ = try s.append(a, sid, "user", "{\"text\":\"b\"}", .{});
    const p = try s.headPath(a, sid);
    try std.testing.expectEqual(@as(usize, 2), p.len);
    try std.testing.expectEqualStrings("{\"text\":\"b\"}", p[1].payload);
    try std.testing.expectEqual(@as(usize, 3), (try s.allEvents(a, sid)).len);
    try std.testing.expectError(error.NotInSession, s.setHead("other", e1.id));

    // a forked child starts on the parent's event: its path includes the parent's history
    const child = try s.createSession(a, "/w", .{ .parent_session = sid, .head = e1.id, .agent = "explore" });
    _ = try s.append(a, child, "user", "{\"text\":\"c\"}", .{});
    try std.testing.expectEqual(@as(usize, 2), (try s.headPath(a, child)).len);
    try std.testing.expectEqual(@as(usize, 1), (try s.allEvents(a, child)).len);
    try std.testing.expectEqual(@as(usize, 1), (try s.listSessions(a, 10)).len);
    const kids = try s.children(a, sid);
    try std.testing.expectEqual(@as(usize, 1), kids.len);
    try std.testing.expectEqualStrings("explore", kids[0].agent);

    // MCP 2026-07-28 catalog TTL & cacheScope
    const rows = [_]CatalogRow{.{ .server = "srv", .name = "ping", .description = "d", .schema = "{}" }};
    // Legacy (expires_ns == 0) stays fresh
    try s.catalogPut("srv", &rows);
    try std.testing.expect(try s.catalogFresh("srv", ""));
    // Positive future TTL + public scope is fresh for any auth_hash
    const now = util.nowNs(io);
    try s.catalogPutWithMeta("srv", &rows, .{ .expires_ns = now + 60 * std.time.ns_per_s, .cache_scope = "public", .auth_hash = "aaa" });
    try std.testing.expect(try s.catalogFresh("srv", "bbb"));
    // Private scope is only fresh for matching auth_hash
    try s.catalogPutWithMeta("srv", &rows, .{ .expires_ns = now + 60 * std.time.ns_per_s, .cache_scope = "private", .auth_hash = "aaa" });
    try std.testing.expect(try s.catalogFresh("srv", "aaa"));
    try std.testing.expect(!try s.catalogFresh("srv", "bbb"));
    // Expired TTL is stale
    try s.catalogPutWithMeta("srv", &rows, .{ .expires_ns = now - 1, .cache_scope = "public" });
    try std.testing.expect(!try s.catalogFresh("srv", ""));
}

test "fork copies a prefix, move repoints a tree" {
    var threaded: Io.Threaded = .init(std.testing.allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var msg: [256]u8 = undefined;
    var s = try Store.open(io, ":memory:", &msg);
    defer s.close();

    const sid = try s.createSession(a, "/old", .{});
    const e1 = try s.append(a, sid, "user", "{\"text\":\"a\"}", .{});
    const e2 = try s.append(a, sid, "assistant", "{}", .{});
    const e3 = try s.append(a, sid, "compaction", "{\"keep_from\":\"__E1__\"}", .{});
    _ = e2;
    // point the compaction at the first event, as the compactor does
    s.db.run("UPDATE events SET payload = ? WHERE id = ?", .{ try std.fmt.allocPrint(a, "{{\"keep_from\":\"{s}\"}}", .{e1.id}), e3.id }) catch {};

    const f1 = try s.forkSession(a, sid, e3.id, "copy");
    const copied = try s.headPath(a, f1);
    try std.testing.expectEqual(@as(usize, 3), copied.len);
    try std.testing.expectEqualStrings("copy", (try s.getSession(a, f1)).?.title);
    try std.testing.expectEqualStrings("/old", (try s.getSession(a, f1)).?.cwd);
    // ids are fresh, and keep_from was remapped into the copy
    try std.testing.expect(!std.mem.eql(u8, copied[0].id, e1.id));
    const keep = json.str(json.parseOrNull(a, copied[2].payload).?, "keep_from");
    try std.testing.expectEqualStrings(copied[0].id, keep);
    // the source keeps its own head and event count
    try std.testing.expectEqual(@as(usize, 3), (try s.headPath(a, sid)).len);

    // a shorter fork stops at the event it names
    const f2 = try s.forkSession(a, sid, e1.id, "");
    try std.testing.expectEqual(@as(usize, 1), (try s.headPath(a, f2)).len);
    try std.testing.expectError(error.NotFound, s.forkSession(a, sid, "e_missing", ""));
    try std.testing.expectError(error.NotFound, s.forkSession(a, "s_missing", e1.id, ""));

    // a fork is a copy: appending to it leaves the source alone
    _ = try s.append(a, f1, "user", "{\"text\":\"fork\"}", .{});
    try std.testing.expectEqual(@as(usize, 3), (try s.headPath(a, sid)).len);
    try std.testing.expectEqual(@as(usize, 4), (try s.headPath(a, f1)).len);

    // move: the session and its children that shared the cwd follow it
    const kid = try s.createSession(a, "/old", .{ .parent_session = sid, .head = e1.id });
    const kid2 = try s.createSession(a, "/other", .{ .parent_session = sid, .head = e1.id });
    try std.testing.expectEqual(@as(usize, 2), try s.moveSession(a, sid, "/new"));
    try std.testing.expectEqualStrings("/new", (try s.getSession(a, sid)).?.cwd);
    try std.testing.expectEqualStrings("/new", (try s.getSession(a, kid)).?.cwd);
    try std.testing.expectEqualStrings("/other", (try s.getSession(a, kid2)).?.cwd);
    try std.testing.expectEqual(@as(usize, 0), try s.moveSession(a, "s_missing", "/new"));
}

/// A background job a client can see after a restart. Shells are recorded when
/// they start and closed when their reader finishes; recovery reports the ones
/// it finds with a dead pid.
pub const Job = struct {
    id: []const u8,
    kind: []const u8,
    session_id: []const u8,
    summary: []const u8,
    pid: u32,
    started_ns: i64,
    ended_ns: i64 = 0,
    outcome: []const u8 = "",
};

/// Inserts or refreshes a running job.
pub fn jobStart(s: *Store, j: Job) Error!void {
    s.db.run("INSERT INTO jobs(id, kind, session_id, summary, pid, started_ns) VALUES(?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET kind = excluded.kind, session_id = excluded.session_id, summary = excluded.summary, pid = excluded.pid, started_ns = excluded.started_ns, ended_ns = 0, outcome = ''", .{
        j.id, j.kind, j.session_id, j.summary, j.pid, j.started_ns,
    }) catch return error.Sqlite;
}

/// Marks a job finished. A job already ended keeps its first outcome.
pub fn jobEnd(s: *Store, id: []const u8, outcome: []const u8) void {
    s.db.run("UPDATE jobs SET ended_ns = ?, outcome = ? WHERE id = ? AND ended_ns = 0", .{
        util.nowNs(s.io), outcome, id,
    }) catch {};
}

/// Every job that never ended, oldest first.
pub fn jobsRunning(s: *Store, a: Allocator) Error![]Job {
    var out: std.ArrayList(Job) = .empty;
    var st = try s.db.prepare("SELECT id, kind, session_id, summary, pid, started_ns, ended_ns, outcome FROM jobs WHERE ended_ns = 0 ORDER BY started_ns", .{});
    defer st.deinit();
    while (try st.step()) {
        try out.append(a, .{
            .id = try a.dupe(u8, st.text(0)),
            .kind = try a.dupe(u8, st.text(1)),
            .session_id = try a.dupe(u8, st.text(2)),
            .summary = try a.dupe(u8, st.text(3)),
            .pid = @intCast(@max(0, st.int(4))),
            .started_ns = st.int(5),
            .ended_ns = st.int(6),
            .outcome = try a.dupe(u8, st.text(7)),
        });
    }
    return out.toOwnedSlice(a);
}

test "job records: start, end, and running" {
    var threaded: Io.Threaded = .init(std.testing.allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var msg: [256]u8 = undefined;
    var s = try Store.open(io, ":memory:", &msg);
    defer s.close();

    try s.jobStart(.{ .id = "shell:sh_1", .kind = "shell", .session_id = "s1", .summary = "sleep 60", .pid = 1234, .started_ns = 10 });
    try s.jobStart(.{ .id = "shell:sh_2", .kind = "shell", .session_id = "s1", .summary = "make", .pid = 1235, .started_ns = 11 });
    const running = try s.jobsRunning(a);
    try std.testing.expectEqual(@as(usize, 2), running.len);

    s.jobEnd("shell:sh_1", "exited");
    const left = try s.jobsRunning(a);
    try std.testing.expectEqual(@as(usize, 1), left.len);
    try std.testing.expectEqualStrings("shell:sh_2", left[0].id);

    // A second end keeps the first outcome.
    s.jobEnd("shell:sh_1", "interrupted");
    const all = try s.jobsRunning(a);
    try std.testing.expectEqual(@as(usize, 1), all.len);
}

/// The session's instruction fingerprint map (JSON), or "" when no baseline
/// was recorded yet.
pub fn instructions(s: *Store, a: Allocator, sid: []const u8) Error![]const u8 {
    var st = try s.db.prepare("SELECT instructions FROM sessions WHERE id = ?", .{sid});
    defer st.deinit();
    if (!try st.step()) return error.NotFound;
    return a.dupe(u8, st.text(0));
}

/// Replaces the fingerprint map. Best effort: losing it only means the next
/// turn records a baseline again.
pub fn setInstructions(s: *Store, sid: []const u8, text: []const u8) void {
    s.db.run("UPDATE sessions SET instructions = ? WHERE id = ?", .{ text, sid }) catch {};
}
