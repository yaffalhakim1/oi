//! Content-addressed artifact blobs under `<data_dir>/artifacts/blobs`.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Store = @import("Store.zig");
const artifacts = @import("artifacts.zig");
const sqlite = @import("sqlite.zig");

pub const Error = error{ NotFound, TooLarge, Storage, OutOfMemory };

const is_windows = builtin.os.tag == .windows;

// ---- content files ------------------------------------------------------------

fn blobDir(a: Allocator, data_dir: []const u8, hash: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(a, "{s}/artifacts/blobs/{s}", .{ data_dir, hash[0..2] });
}

fn blobPath(a: Allocator, data_dir: []const u8, hash: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(a, "{s}/artifacts/blobs/{s}/{s}", .{ data_dir, hash[0..2], hash });
}

fn hashOk(hash: []const u8) bool {
    if (hash.len != 64) return false;
    for (hash) |c| if (!std.ascii.isHex(c)) return false;
    return true;
}

fn fileExists(io: Io, path: []const u8) bool {
    const st = Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = false }) catch return false;
    return st.kind == .file;
}

/// Stores `data` by SHA-256 hash. A crash can leave an orphan temporary file
/// but never changes an existing blob: blobs are immutable.
pub fn writeBlob(a: Allocator, io: Io, data_dir: []const u8, data: []const u8) Error![64]u8 {
    const h = Store.hashOf(data);
    const hs: []const u8 = &h;
    const dir_path = try blobDir(a, data_dir, hs);
    const final = try blobPath(a, data_dir, hs);
    const cwd = Io.Dir.cwd();
    cwd.createDirPath(io, dir_path) catch return error.Storage;
    if (fileExists(io, final)) return h;
    var rnd: [6]u8 = undefined;
    io.random(&rnd);
    const tmp = try std.fmt.allocPrint(a, "{s}.{s}.tmp", .{ final, std.fmt.bytesToHex(rnd, .lower) });
    const perms: Io.File.Permissions = if (is_windows) .default_file else .fromMode(0o600);
    cwd.writeFile(io, .{ .sub_path = tmp, .data = data, .flags = .{ .permissions = perms } }) catch {
        cwd.deleteFile(io, tmp) catch {};
        return error.Storage;
    };
    cwd.rename(tmp, cwd, final, io) catch |e| {
        cwd.deleteFile(io, tmp) catch {};
        // Another writer won the race: the content is identical by hash.
        if (fileExists(io, final)) return h;
        if (e == error.PathAlreadyExists) return error.Storage;
        return error.Storage;
    };
    return h;
}

pub fn readBlob(a: Allocator, io: Io, data_dir: []const u8, hash: []const u8, limit: usize) Error![]u8 {
    if (!hashOk(hash)) return error.Storage;
    const path = try blobPath(a, data_dir, hash);
    const file = Io.Dir.cwd().openFile(io, path, .{ .allow_directory = false, .follow_symlinks = false }) catch |e| switch (e) {
        error.FileNotFound => return error.NotFound,
        else => return error.Storage,
    };
    defer file.close(io);
    const size = file.length(io) catch return error.Storage;
    if (size > limit) return error.TooLarge;
    if (size > std.math.maxInt(usize)) return error.TooLarge;
    const buf = try a.alloc(u8, @intCast(size));
    const got = file.readPositionalAll(io, buf, 0) catch return error.Storage;
    if (got != buf.len) return error.Storage;
    return buf;
}

/// Deletes blob files that no artifact version references. Best effort:
/// called after a session delete, so shared blobs stay and orphans go.
pub fn sweepOrphanBlobs(a: Allocator, io: Io, db: sqlite.Db, data_dir: []const u8) void {
    var referenced: std.StringHashMapUnmanaged(void) = .empty;
    var st = db.prepare("SELECT DISTINCT content_hash FROM artifact_versions", .{}) catch return;
    defer st.deinit();
    while (st.step() catch false) {
        const h = st.text(0);
        if (h.len == 0) continue;
        const key = a.dupe(u8, h) catch continue;
        referenced.put(a, key, {}) catch {};
    }
    const root = std.fmt.allocPrint(a, "{s}/artifacts/blobs", .{data_dir}) catch return;
    var dir = Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .directory) continue;
        const subpath = std.fmt.allocPrint(a, "{s}/{s}", .{ root, entry.name }) catch continue;
        sweepSubdir(a, io, subpath, &referenced);
    }
}

fn sweepSubdir(a: Allocator, io: Io, subpath: []const u8, referenced: *const std.StringHashMapUnmanaged(void)) void {
    var sub = Io.Dir.cwd().openDir(io, subpath, .{ .iterate = true }) catch return;
    defer sub.close(io);
    var doomed: std.ArrayList([]const u8) = .empty;
    var it = sub.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .file) continue;
        if (!hashOk(entry.name)) continue;
        if (referenced.contains(entry.name)) continue;
        const name = a.dupe(u8, entry.name) catch continue;
        doomed.append(a, name) catch continue;
    }
    for (doomed.items) |name| sub.deleteFile(io, name) catch {};
}

