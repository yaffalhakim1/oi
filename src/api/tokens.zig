//! Paired device tokens: list them, revoke one.
//!
//! A pairing still hands out an HMAC session token signed by the server secret.
//! This record keeps its SHA-256 with a name and a timestamp, so one device can
//! be revoked without rotating the secret and locking out the others. The secret
//! itself always works (it is not in this list, and revoking it is not offered).

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const json = @import("../json.zig");
const util = @import("../util.zig");
const builtin = @import("builtin");

pub const Entry = struct {
    id: []const u8,
    name: []const u8,
    /// Lowercase hex SHA-256 of the token.
    hash: []const u8,
    created_ns: i64,
    /// 0 while the token still works.
    revoked_ns: i64 = 0,
};

pub const max_file = 256 * 1024;

/// The hash form stored on disk and compared on each request.
pub fn hashHex(token: []const u8, out: *[64]u8) []const u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(token, &digest, .{});
    return std.fmt.bufPrint(out, "{s}", .{std.fmt.bytesToHex(digest, .lower)}) catch "";
}

pub const Store = struct {
    arena: std.heap.ArenaAllocator,
    io: Io,
    dir: []const u8,
    list: std.ArrayList(Entry) = .empty,
    mu: Io.Mutex = .init,

    /// `dir` must outlive the store (it is the data directory from the kernel
    /// arena).
    pub fn init(parent: Allocator, io: Io, dir: []const u8) Store {
        return .{ .arena = .init(parent), .io = io, .dir = dir };
    }

    pub fn deinit(s: *Store) void {
        s.arena.deinit();
    }

    /// Reads tokens.json. A missing or unparsable file means "none", never a
    /// failed start.
    pub fn load(s: *Store) void {
        const a = s.arena.allocator();
        const path = util.join(a, &.{ s.dir, "tokens.json" }) catch return;
        const data = util.readFile(a, s.io, path, max_file) orelse return;
        const v = json.parseOrNull(a, data) orelse return;
        for (json.arr(v, "tokens")) |item| {
            if (item != .object) continue;
            const hash = json.str(item, "hash");
            if (hash.len != 64) continue;
            s.list.append(a, .{
                .id = a.dupe(u8, json.str(item, "id")) catch continue,
                .name = a.dupe(u8, json.str(item, "name")) catch continue,
                .hash = a.dupe(u8, hash) catch continue,
                .created_ns = json.int(item, "created_ns"),
                .revoked_ns = json.int(item, "revoked_ns"),
            }) catch {};
        }
    }

    /// Records a freshly issued token and returns its id. Persisting is best
    /// effort: a read-only data directory must not break pairing.
    pub fn add(s: *Store, token: []const u8, name: []const u8) ![]const u8 {
        var hex: [64]u8 = undefined;
        const h = hashHex(token, &hex);
        var idbuf: [16]u8 = undefined;
        s.io.random(idbuf[0..6]);
        s.mu.lockUncancelable(s.io);
        defer s.mu.unlock(s.io);
        const a = s.arena.allocator();
        const id = try std.fmt.allocPrint(a, "tk_{s}", .{std.fmt.bytesToHex(idbuf[0..6], .lower)});
        try s.list.append(a, .{
            .id = id,
            .name = if (name.len > 0) try a.dupe(u8, name) else try a.dupe(u8, "device"),
            .hash = try a.dupe(u8, h),
            .created_ns = util.nowNs(s.io),
        });
        s.persist();
        return id;
    }

    /// Marks one entry revoked. False when the id is unknown or already off.
    pub fn revoke(s: *Store, id: []const u8) bool {
        s.mu.lockUncancelable(s.io);
        defer s.mu.unlock(s.io);
        for (s.list.items) |*e| {
            if (!std.mem.eql(u8, e.id, id)) continue;
            if (e.revoked_ns != 0) return false;
            e.revoked_ns = util.nowNs(s.io);
            s.persist();
            return true;
        }
        return false;
    }

    /// Whether a presented token is one of this store's revoked entries.
    pub fn revoked(s: *Store, token: []const u8) bool {
        if (s.list.items.len == 0) return false;
        var hex: [64]u8 = undefined;
        const h = hashHex(token, &hex);
        if (h.len == 0) return false;
        s.mu.lockUncancelable(s.io);
        defer s.mu.unlock(s.io);
        for (s.list.items) |e| {
            if (e.revoked_ns == 0) continue;
            if (std.mem.eql(u8, e.hash, h)) return true;
        }
        return false;
    }

    /// Rewrites tokens.json through a temporary file. The caller holds `mu`.
    fn persist(s: *Store) void {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var arr = json.emptyArray(a);
        for (s.list.items) |e| {
            var obj = json.emptyObject();
            obj.object.put(a, "id", .{ .string = e.id }) catch continue;
            obj.object.put(a, "name", .{ .string = e.name }) catch continue;
            obj.object.put(a, "hash", .{ .string = e.hash }) catch continue;
            obj.object.put(a, "created_ns", .{ .integer = e.created_ns }) catch continue;
            obj.object.put(a, "revoked_ns", .{ .integer = e.revoked_ns }) catch continue;
            arr.array.append(obj) catch continue;
        }
        var root = json.emptyObject();
        root.object.put(a, "tokens", arr) catch return;
        const out = json.stringifyOpts(a, root, .{ .pretty = true }) catch return;
        const path = std.fmt.allocPrint(a, "{s}/tokens.json", .{s.dir}) catch return;
        const tmp = std.fmt.allocPrint(a, "{s}/tokens.json.tmp", .{s.dir}) catch return;
        const perms: Io.File.Permissions = if (builtin.os.tag == .windows) .default_file else .fromMode(0o600);
        const dir = Io.Dir.cwd();
        dir.createDirPath(s.io, s.dir) catch {};
        {
            const f = dir.createFile(s.io, tmp, .{ .permissions = perms }) catch return;
            defer f.close(s.io);
            f.writeStreamingAll(s.io, out) catch return;
        }
        dir.rename(tmp, dir, path, s.io) catch |e| switch (e) {
            error.CrossDevice, error.AccessDenied, error.FileBusy => {
                const f = dir.createFile(s.io, path, .{ .permissions = perms, .truncate = true }) catch return;
                defer f.close(s.io);
                f.writeStreamingAll(s.io, out) catch return;
            },
            else => {},
        };
    }
};

test "hash is stable and 64 hex characters" {
    var a: [64]u8 = undefined;
    const h = hashHex("tk_example", &a);
    try std.testing.expectEqual(@as(usize, 64), h.len);
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings(h, hashHex("tk_example", &b));
    var c: [64]u8 = undefined;
    try std.testing.expect(!std.mem.eql(u8, h, hashHex("tk_other", &c)));
}

test "add, revoke, and persistence" {
    var threaded: Io.Threaded = .init(std.testing.allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    const dir = "zig-cache-test-tokens";
    defer Io.Dir.cwd().deleteTree(io, dir) catch {};

    var store = Store.init(std.testing.allocator, io, dir);
    defer store.deinit();
    store.load();
    try std.testing.expectEqual(@as(usize, 0), store.list.items.len);

    const id = try store.add("token-one", "phone");
    try std.testing.expect(std.mem.startsWith(u8, id, "tk_"));
    try std.testing.expect(!store.revoked("token-one"));
    try std.testing.expect(!store.revoked("token-two"));
    try std.testing.expect(store.revoke(id));
    try std.testing.expect(store.revoked("token-one"));
    try std.testing.expect(!store.revoke(id)); // already revoked

    // A fresh store reads the same entries back, revocation included.
    var again = Store.init(std.testing.allocator, io, dir);
    defer again.deinit();
    again.load();
    try std.testing.expectEqual(@as(usize, 1), again.list.items.len);
    try std.testing.expect(again.revoked("token-one"));

    // A corrupt file means no tokens, not a failed start.
    util.writeFile(io, "zig-cache-test-tokens/tokens.json", "{not json") catch {};
    var broken = Store.init(std.testing.allocator, io, dir);
    defer broken.deinit();
    broken.load();
    try std.testing.expectEqual(@as(usize, 0), broken.list.items.len);
}
