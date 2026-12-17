//! Durable prompt inbox: prompts that wait for a turn boundary.
//!
//! A row is pending input, not history. When a turn starts it, or a client
//! steers it, the row is deleted and the turn writes the real message. The
//! table lives in the same SQLite file as the sessions, so a queued prompt
//! survives a daemon restart.

const std = @import("std");
const Allocator = std.mem.Allocator;
const sqlite = @import("sqlite.zig");
const Io = std.Io;

pub const Row = struct {
    id: []const u8,
    client_id: []const u8,
    delivery: []const u8,
    body: []const u8,
};

pub const Error = error{ Sqlite, OutOfMemory };

/// Adds one pending prompt. A repeated client id returns the row that already
/// exists, so a retried request does not queue the same text twice.
pub fn add(io: Io, db: sqlite.Db, a: Allocator, sid: []const u8, client_id: []const u8, delivery: []const u8, body: []const u8, now_ns: i64) Error![]const u8 {
    if (client_id.len > 0) {
        if (try find(db, a, sid, client_id)) |hit| return hit.id;
    }
    var buf: [8]u8 = undefined;
    io.random(&buf);
    const id = try std.fmt.allocPrint(a, "qi_{s}", .{std.fmt.bytesToHex(buf, .lower)});
    db.run("INSERT INTO inbox(id, session_id, client_id, delivery, body, created_ns) VALUES(?, ?, ?, ?, ?, ?)", .{ id, sid, client_id, delivery, body, now_ns }) catch return error.Sqlite;
    return id;
}

pub fn find(db: sqlite.Db, a: Allocator, sid: []const u8, client_id: []const u8) Error!?Row {
    var st = db.prepare("SELECT id, client_id, delivery, body FROM inbox WHERE session_id = ? AND client_id = ?", .{ sid, client_id }) catch return error.Sqlite;
    defer st.deinit();
    if (!(try st.step())) return null;
    return @as(?Row, try row(a, &st));
}

/// Changes how a pending prompt is delivered. Returns false when no such row.
pub fn setDelivery(db: sqlite.Db, sid: []const u8, id: []const u8, delivery: []const u8) Error!bool {
    db.run("UPDATE inbox SET delivery = ? WHERE session_id = ? AND id = ?", .{ delivery, sid, id }) catch return error.Sqlite;
    return sqlite.Db.changes(db) > 0;
}

/// True when a steered prompt waits for the next step boundary.
pub fn hasSteer(db: sqlite.Db, sid: []const u8) Error!bool {
    var st = db.prepare("SELECT 1 FROM inbox WHERE session_id = ? AND delivery = 'steer' LIMIT 1", .{sid}) catch return error.Sqlite;
    defer st.deinit();
    return try st.step();
}

/// Every pending prompt for the session, oldest first.
pub fn list(db: sqlite.Db, a: Allocator, sid: []const u8) Error![]Row {
    var out: std.ArrayList(Row) = .empty;
    var st = db.prepare("SELECT id, client_id, delivery, body FROM inbox WHERE session_id = ? ORDER BY rowid", .{sid}) catch return error.Sqlite;
    defer st.deinit();
    while (try st.step()) try out.append(a, try row(a, &st));
    return out.toOwnedSlice(a);
}

/// Takes the oldest queued prompt, or null. One queued prompt starts per turn
/// end, so the caller runs this once.
pub fn take(db: sqlite.Db, a: Allocator, sid: []const u8) Error!?Row {
    return takeWhere(db, a, "session_id = ? AND delivery = 'queue'", .{sid});
}

/// Takes the oldest steered prompt, or null. A stopped turn resumes only
/// steers; queued prompts stay parked until the user sends one.
pub fn takeSteer(db: sqlite.Db, a: Allocator, sid: []const u8) Error!?Row {
    return takeWhere(db, a, "session_id = ? AND delivery = 'steer'", .{sid});
}

/// Takes the next prompt for an idle session: every steer goes before the
/// oldest queued prompt, as the agent reads steers first.
pub fn takeNext(db: sqlite.Db, a: Allocator, sid: []const u8) Error!?Row {
    const hit: ?Row = blk: {
        var st = db.prepare("SELECT id, client_id, delivery, body FROM inbox WHERE session_id = ? ORDER BY CASE delivery WHEN 'steer' THEN 0 ELSE 1 END, rowid LIMIT 1", .{sid}) catch return error.Sqlite;
        defer st.deinit();
        if (!(try st.step())) break :blk null;
        break :blk try row(a, &st);
    };
    const found = hit orelse return null;
    db.run("DELETE FROM inbox WHERE session_id = ? AND id = ?", .{ sid, found.id }) catch return error.Sqlite;
    return found;
}

/// Takes every steered prompt, oldest first, for the turn's next step.
pub fn takeSteers(db: sqlite.Db, a: Allocator, sid: []const u8) Error![]Row {
    var out: std.ArrayList(Row) = .empty;
    {
        var st = db.prepare("SELECT id, client_id, delivery, body FROM inbox WHERE session_id = ? AND delivery = 'steer' ORDER BY rowid", .{sid}) catch return error.Sqlite;
        defer st.deinit();
        while (try st.step()) try out.append(a, try row(a, &st));
    }
    if (out.items.len == 0) return out.toOwnedSlice(a);
    db.run("DELETE FROM inbox WHERE session_id = ? AND delivery = 'steer'", .{sid}) catch return error.Sqlite;
    return out.toOwnedSlice(a);
}

/// Takes one row by id. Steering a queued prompt early uses this.
pub fn takeById(db: sqlite.Db, a: Allocator, sid: []const u8, id: []const u8) Error!?Row {
    return takeWhere(db, a, "session_id = ? AND id = ?", .{ sid, id });
}

fn takeWhere(db: sqlite.Db, a: Allocator, where: []const u8, args: anytype) Error!?Row {
    const sql = try std.fmt.allocPrint(a, "DELETE FROM inbox WHERE id = (SELECT id FROM inbox WHERE {s} ORDER BY rowid LIMIT 1) RETURNING id, client_id, delivery, body", .{where});
    var st = db.prepare(sql, args) catch return error.Sqlite;
    defer st.deinit();
    if (!(try st.step())) return null;
    return @as(?Row, try row(a, &st));
}

pub fn cancel(db: sqlite.Db, sid: []const u8, id: []const u8) Error!bool {
    db.run("DELETE FROM inbox WHERE session_id = ? AND id = ?", .{ sid, id }) catch return error.Sqlite;
    return sqlite.Db.changes(db) > 0;
}

fn row(a: Allocator, st: *sqlite.Stmt) Error!Row {
    return .{
        .id = try a.dupe(u8, st.text(0)),
        .client_id = try a.dupe(u8, st.text(1)),
        .delivery = try a.dupe(u8, st.text(2)),
        .body = try a.dupe(u8, st.blob(3)),
    };
}

test "inbox: add is idempotent, take runs one at a time" {
    var threaded: Io.Threaded = .init(std.testing.allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var msg: [256]u8 = undefined;
    var st = try @import("Store.zig").open(io, ":memory:", &msg);
    defer st.close();

    const first = try add(io, st.db, a, "s1", "", "queue", "{\"text\":\"one\"}", 1);
    const cid = try add(io, st.db, a, "s1", "c1", "queue", "{\"text\":\"two\"}", 2);
    const again = try add(io, st.db, a, "s1", "c1", "queue", "{\"text\":\"two\"}", 3);
    try std.testing.expectEqualStrings(cid, again);

    const rows = try list(st.db, a, "s1");
    try std.testing.expectEqual(@as(usize, 2), rows.len);
    const taken = (try take(st.db, a, "s1")).?;
    try std.testing.expectEqualStrings(first, taken.id);
    try std.testing.expect((try take(st.db, a, "s1")) != null);
    try std.testing.expect((try take(st.db, a, "s1")) == null);
    try std.testing.expect(!(try cancel(st.db, "s1", "nope")));
}


test "inbox: steers are taken in order, then the queue head" {
    var threaded: Io.Threaded = .init(std.testing.allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var msg: [256]u8 = undefined;
    var st = try @import("Store.zig").open(io, ":memory:", &msg);
    defer st.close();

    _ = try add(io, st.db, a, "s1", "", "queue", "{\"text\":\"q1\"}", 1);
    const s1 = try add(io, st.db, a, "s1", "", "steer", "{\"text\":\"s1\"}", 2);
    _ = try add(io, st.db, a, "s1", "", "queue", "{\"text\":\"q2\"}", 3);
    const s2 = try add(io, st.db, a, "s1", "", "steer", "{\"text\":\"s2\"}", 4);
    try std.testing.expect(try hasSteer(st.db, "s1"));

    const steers = try takeSteers(st.db, a, "s1");
    try std.testing.expectEqual(@as(usize, 2), steers.len);
    try std.testing.expectEqualStrings(s1, steers[0].id);
    try std.testing.expectEqualStrings(s2, steers[1].id);
    try std.testing.expect(!(try hasSteer(st.db, "s1")));

    const q1 = (try takeNext(st.db, a, "s1")).?;
    try std.testing.expectEqualStrings("q1", jsonText(q1.body));
    const q2 = (try takeNext(st.db, a, "s1")).?;
    try std.testing.expectEqualStrings("q2", jsonText(q2.body));
    try std.testing.expect((try takeNext(st.db, a, "s1")) == null);
}

test "inbox: delivery changes between steer and queue" {
    var threaded: Io.Threaded = .init(std.testing.allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var msg: [256]u8 = undefined;
    var st = try @import("Store.zig").open(io, ":memory:", &msg);
    defer st.close();

    const id = try add(io, st.db, a, "s1", "", "queue", "{\"text\":\"wait\"}", 1);
    try std.testing.expect(!(try hasSteer(st.db, "s1")));
    try std.testing.expect(try setDelivery(st.db, "s1", id, "steer"));
    try std.testing.expect(try hasSteer(st.db, "s1"));
    try std.testing.expect(try setDelivery(st.db, "s1", id, "queue"));
    try std.testing.expect(!(try hasSteer(st.db, "s1")));
    try std.testing.expect(!(try setDelivery(st.db, "s1", "missing", "steer")));
}

fn jsonText(body: []const u8) []const u8 {
    const open = "{\"text\":\"";
    if (!std.mem.startsWith(u8, body, open)) return body;
    const rest = body[open.len..];
    const end = std.mem.indexOfScalar(u8, rest, '"') orelse rest.len;
    return rest[0..end];
}
