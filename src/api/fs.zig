//! File reads, writes and name search for the HTTP routes.
//!
//! Every path this module returns or writes is checked against a root by
//! `resolveWithin`, which canonicalizes both sides, so `..` and symlinks
//! cannot leave the root. A write resolves its parent with `resolveWithin`
//! and checks the leaf with `resolveWrite`, which refuses a symlink target.
//! `readRange` and `writeAt` take an already-resolved path and never resolve
//! again: the route resolves once, then calls them.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const path = std.fs.path;

/// Maximum bytes one `readRange` call returns (8 MiB).
pub const max_read = 8 * 1024 * 1024;
/// Maximum body one `writeAt` call accepts (32 MiB).
pub const max_write = 32 * 1024 * 1024;
/// Maximum matches `findJson` returns (200).
pub const max_find = 200;
/// Maximum directory entries one `findJson` walk examines (20,000).
pub const max_entries = 20_000;
/// Directory names `findJson` never descends into.
pub const skip_dirs = [_][]const u8{ ".git", "node_modules", ".zig-cache", "zig-out" };

/// Entries visited between two clock reads while `findJson` watches its
/// deadline (64: cheap, and the overshoot is far below one millisecond).
const deadline_check_every = 64;

const is_windows = builtin.os.tag == .windows;

// ---- resolveWithin ----------------------------------------------------------

pub const ResolveError = Allocator.Error ||
    Io.Dir.RealPathFileError ||
    Io.Dir.StatFileError ||
    error{
        /// The request path contains a NUL byte or is drive-relative ("C:foo").
        InvalidPath,
        /// The canonical result is not `root` and is not inside `root`.
        Outside,
        /// `root` or `requested` does not exist.
        NotFound,
        /// `root` is not a directory, or a path component is a file.
        NotADirectory,
    };

/// Resolves `requested` against `root` and returns a canonical absolute path.
///
/// The result is owned by `a`; free it with `a.free`. Both sides are
/// canonicalized before they are compared, so a symlink whose target lies
/// outside `root` is refused. `..` is accepted only while the canonical result
/// stays inside `root`. An absolute `requested` is accepted when it is inside
/// `root`.
///
/// Bad input errors: `error.InvalidPath` for a NUL byte or a drive-relative
/// path such as "C:foo"; `error.Outside` when the canonical path escapes;
/// `error.NotFound` when `root` or `requested` is missing; and
/// `error.NotADirectory` when `root` is not a directory or a component is a
/// file. Other filesystem errors pass through unchanged.
pub fn resolveWithin(a: Allocator, io: Io, root: []const u8, requested: []const u8) ResolveError![]u8 {
    if (std.mem.findScalar(u8, requested, 0) != null) return error.InvalidPath;
    if (isDriveRelative(requested)) return error.InvalidPath;
    if (root.len == 0 or std.mem.findScalar(u8, root, 0) != null) return error.InvalidPath;

    const root_canon = canonical(a, io, root) catch |e| return mapResolveErr(e);
    defer a.free(root_canon);
    const root_stat = Io.Dir.cwd().statFile(io, root_canon, .{}) catch |e| return mapResolveErr(e);
    if (root_stat.kind != .directory) return error.NotADirectory;

    const candidate = if (requested.len == 0)
        try a.dupe(u8, root_canon)
    else if (path.isAbsolute(requested))
        try a.dupe(u8, requested)
    else
        try path.join(a, &.{ root_canon, requested });
    defer a.free(candidate);

    const resolved = canonical(a, io, candidate) catch |e| {
        // Windows reports a missing child below a file as FileNotFound; the
        // contract calls that NotADirectory.
        if (e == error.FileNotFound and hasFileComponent(io, candidate)) return error.NotADirectory;
        return mapResolveErr(e);
    };
    errdefer a.free(resolved);
    if (!within(root_canon, resolved)) return error.Outside;
    return resolved;
}

/// Resolves a write target inside `root`: the parent goes through
/// `resolveWithin` and the final name must not be a symlink. A missing leaf is
/// accepted so a new file can be created; a symlink leaf is refused because
/// `createFile` would follow it outside the root. The result is owned by `a`.
pub fn resolveWrite(a: Allocator, io: Io, root: []const u8, requested: []const u8) ResolveError![]u8 {
    if (std.mem.findScalar(u8, requested, 0) != null) return error.InvalidPath;
    if (isDriveRelative(requested)) return error.InvalidPath;
    if (requested.len == 0) return error.InvalidPath;
    const base = path.basename(requested);
    if (base.len == 0 or std.mem.eql(u8, base, ".") or std.mem.eql(u8, base, "..")) return error.InvalidPath;
    const parent_raw = path.dirname(requested) orelse "";
    const parent = try resolveWithin(a, io, root, parent_raw);
    defer a.free(parent);
    const leaf = try path.join(a, &.{ parent, base });
    errdefer a.free(leaf);
    const st = Io.Dir.cwd().statFile(io, leaf, .{ .follow_symlinks = false }) catch |e| switch (e) {
        error.FileNotFound => return leaf,
        else => return mapResolveErr(e),
    };
    if (st.kind == .sym_link) return error.Outside;
    if (st.kind == .directory) return error.NotADirectory;
    return leaf;
}

/// True when an existing component of `p` is not a directory and more
/// components follow it.
fn hasFileComponent(io: Io, p: []const u8) bool {
    var it = path.componentIterator(p);
    while (it.next()) |c| {
        const st = Io.Dir.cwd().statFile(io, c.path, .{}) catch return false;
        if (st.kind != .directory) return true;
    }
    return false;
}

/// Canonical absolute path owned by `a`; `realPathFileAlloc` is avoided
/// because its sentinel slice does not free with the plain length.
fn canonical(a: Allocator, io: Io, p: []const u8) (Io.Dir.RealPathFileError || Allocator.Error)![]u8 {
    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const n = try Io.Dir.cwd().realPathFile(io, p, &buf);
    return a.dupe(u8, buf[0..n]);
}

fn mapResolveErr(e: anyerror) ResolveError {
    return switch (e) {
        error.FileNotFound => error.NotFound,
        error.NotDir => error.NotADirectory,
        else => @errorCast(e),
    };
}

/// True for "C:foo" (relative to the current directory of drive C) but not
/// for "C:\foo" (absolute).
fn isDriveRelative(p: []const u8) bool {
    if (p.len < 2 or p[1] != ':' or !std.ascii.isAlphabetic(p[0])) return false;
    return p.len == 2 or !path.isSep(p[2]);
}

/// `child` equals `root` or sits below it. Windows compares case-insensitively.
fn within(root: []const u8, child: []const u8) bool {
    if (child.len < root.len) return false;
    if (!prefixEql(child[0..root.len], root)) return false;
    if (child.len == root.len) return true;
    // a volume root keeps its trailing separator ("C:\")
    if (path.isSep(root[root.len - 1])) return true;
    return path.isSep(child[root.len]);
}

fn prefixEql(a: []const u8, b: []const u8) bool {
    return if (is_windows) std.ascii.eqlIgnoreCase(a, b) else std.mem.eql(u8, a, b);
}

// ---- readRange --------------------------------------------------------------

pub const Range = struct {
    /// Bytes starting at `start`; owned by the allocator passed to `readRange`.
    data: []u8,
    /// Total file size in bytes.
    size: u64,
    /// True when `start + data.len == size`.
    eof: bool,
};

pub const ReadError = Allocator.Error ||
    Io.File.OpenError ||
    Io.File.StatError ||
    Io.File.ReadPositionalError;

/// Reads at most `max` bytes at `start` from the already-resolved `path`.
///
/// The returned `data` is owned by `a`; free it with `a.free`. No more than
/// `max_read` bytes are returned even when `max` is larger. `start` past the
/// end yields empty data; `eof` follows the exact rule
/// `start + data.len == size`. A missing path or a directory surfaces as the
/// matching filesystem error (`error.FileNotFound`, `error.IsDir`, ...).
pub fn readRange(a: Allocator, io: Io, p: []const u8, start: u64, max: usize) ReadError!Range {
    const file = try Io.Dir.cwd().openFile(io, p, .{ .allow_directory = false });
    defer file.close(io);
    const size = try file.length(io);
    const want = clampedReadLen(size, start, max);
    const buf = try a.alloc(u8, want);
    errdefer a.free(buf);
    const got = try file.readPositionalAll(io, buf, start);
    if (got == want) return .{ .data = buf, .size = size, .eof = start + got == size };
    // The file shrank between `length` and the read; keep the bytes we got.
    const short = try a.dupe(u8, buf[0..got]);
    a.free(buf);
    return .{ .data = short, .size = size, .eof = start + got == size };
}

fn clampedReadLen(size: u64, start: u64, max: usize) usize {
    if (start >= size) return 0;
    const remaining = size - start;
    const cap: u64 = @min(@as(u64, max), @as(u64, max_read));
    return @intCast(@min(remaining, cap));
}

// ---- writeAt ----------------------------------------------------------------

pub const WriteError = Io.Dir.CreateDirPathError ||
    Io.Dir.OpenError ||
    Io.File.OpenError ||
    Io.File.SetLengthError ||
    Io.File.Writer.Error ||
    error{TooLarge};

/// Opens `base` below `dir` for overwriting without following a symlink leaf.
/// `openFile` with `follow_symlinks = false` refuses a reparse point or symlink;
/// an exclusive create closes the race when the file does not exist yet.
fn openForWrite(dir: Io.Dir, io: Io, base: []const u8) Io.File.OpenError!Io.File {
    while (true) {
        const file = dir.openFile(io, base, .{
            .mode = .write_only,
            .allow_directory = false,
            .follow_symlinks = false,
        }) catch |e| switch (e) {
            error.FileNotFound => {
                return dir.createFile(io, base, .{ .exclusive = true }) catch |ce| switch (ce) {
                    error.PathAlreadyExists => continue,
                    else => return ce,
                };
            },
            else => return e,
        };
        return file;
    }
}

/// Creates parent directories, writes `data` below the resolved parent of
/// `path`, and returns the number of bytes written. The leaf is opened through
/// the parent directory without following symlinks, so a symlink swapped in
/// after `resolveWrite` cannot redirect the write.
///
/// `error.TooLarge` is returned before any directory or file is touched when
/// `data.len` exceeds `max_write`.
pub fn writeAt(a: Allocator, io: Io, p: []const u8, data: []const u8) WriteError!u64 {
    _ = a; // nothing here outlives the call; the allocator stays in the signature for the route contract
    if (data.len > max_write) return error.TooLarge;
    const parent = path.dirname(p) orelse ".";
    const base = path.basename(p);
    try Io.Dir.cwd().createDirPath(io, parent);
    var dir = if (path.isAbsolute(parent))
        try Io.Dir.openDirAbsolute(io, parent, .{})
    else
        try Io.Dir.cwd().openDir(io, parent, .{});
    defer dir.close(io);
    const file = openForWrite(dir, io, base) catch |e| switch (e) {
        error.SymLinkLoop => return error.AccessDenied,
        else => return e,
    };
    defer file.close(io);
    try file.setLength(io, 0);
    try file.writeStreamingAll(io, data);
    return @intCast(data.len);
}

// ---- findJson ---------------------------------------------------------------

pub const FindError = Allocator.Error ||
    Io.Dir.OpenError ||
    Io.Dir.Iterator.Error ||
    Io.Writer.Error ||
    error{ NotFound, NotADirectory };

/// Bounded recursive walk from `root`; returns
/// `{"matches":[{"path","line","text"}]}`.
///
/// `path` is relative to `root` with the platform separator, `line` is 0 (the
/// match is on the name), and `text` is the file name. Matching is a
/// case-insensitive ASCII substring test on the name. Directories in
/// `skip_dirs` are not entered, at most `max` matches are returned (clamped to
/// `max_find`), at most `max_entries` entries are examined, and the walk stops
/// once `deadline_ms` milliseconds of monotonic time have passed. A `deadline_ms`
/// of 0 stops before the first entry.
///
/// The returned JSON is owned by `a`; free it with `a.free`. An empty `query`
/// returns no matches without walking. `error.NotFound` means `root` is
/// missing; `error.NotADirectory` means it is not a directory. Unreadable
/// subdirectories are skipped; an unreadable root ends the walk.
pub fn findJson(a: Allocator, io: Io, root: []const u8, query: []const u8, max: usize, deadline_ms: u64) FindError![]u8 {
    return findWalk(a, io, root, query, max, deadline_ms, max_entries);
}

fn findWalk(a: Allocator, io: Io, root: []const u8, query: []const u8, max: usize, deadline_ms: u64, scan_limit: usize) FindError![]u8 {
    const limit = @min(max, max_find);
    var dir = Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch |e| return switch (e) {
        error.FileNotFound => error.NotFound,
        error.NotDir => error.NotADirectory,
        else => @errorCast(e),
    };
    defer dir.close(io);

    var aw: Io.Writer.Allocating = .init(a);
    errdefer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"matches\":[");
    var found: usize = 0;
    const walk = query.len > 0 and limit > 0 and scan_limit > 0;
    if (walk) {
        var walker = try dir.walkSelectively(a);
        defer walker.deinit();
        const budget: i64 = @intCast(@min(deadline_ms, @as(u64, @intCast(std.math.maxInt(i64)))));
        const deadline_at = Io.Clock.awake.now(io).toMilliseconds() +| budget;
        var scanned: usize = 0;
        while (scanned < scan_limit and found < limit) {
            // one clock read per batch of entries, not per entry
            if (scanned % deadline_check_every == 0 and Io.Clock.awake.now(io).toMilliseconds() >= deadline_at) break;
            const entry = walker.next(io) catch |e| switch (e) {
                // The walker drops a directory it cannot read; the next call
                // continues with the rest of the tree.
                error.AccessDenied, error.PermissionDenied => continue,
                else => |x| return x,
            } orelse break;
            scanned += 1;
            if (entry.kind == .directory) {
                if (!isSkipped(entry.basename)) walker.enter(io, entry) catch |e| switch (e) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => continue,
                };
                continue;
            }
            if (std.ascii.findIgnoreCase(entry.basename, query) == null) continue;
            if (found > 0) try w.writeByte(',');
            try w.writeAll("{\"path\":");
            try writeJsonString(w, entry.path);
            try w.writeAll(",\"line\":0,\"text\":");
            try writeJsonString(w, entry.basename);
            try w.writeByte('}');
            found += 1;
        }
    }
    try w.writeAll("]}");
    return try aw.toOwnedSlice();
}

fn isSkipped(name: []const u8) bool {
    for (skip_dirs) |s| if (std.ascii.eqlIgnoreCase(name, s)) return true;
    return false;
}

/// Writes `s` as a JSON string. Bytes at or above 0x20 pass through, so UTF-8
/// sequences stay intact; control bytes use the short forms or \u00XX.
fn writeJsonString(w: *Io.Writer, s: []const u8) Io.Writer.Error!void {
    try w.writeByte('"');
    for (s) |c| switch (c) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        0x08 => try w.writeAll("\\b"),
        0x0c => try w.writeAll("\\f"),
        else => if (c < 0x20) try w.print("\\u{x:0>4}", .{c}) else try w.writeByte(c),
    };
    try w.writeByte('"');
}

// ---- validators --------------------------------------------------------------

/// Formats Unix seconds as an HTTP-date (RFC 7231 IMF-fixdate), e.g.
/// `Sun, 06 Nov 1994 08:49:37 GMT`. `buf` must hold at least 32 bytes.
/// Returns an empty slice when `buf` is too small.
pub fn httpDate(buf: []u8, unix_secs: i64) []const u8 {
    const secs: u64 = if (unix_secs > 0) @intCast(unix_secs) else 0;
    const es: std.time.epoch.EpochSeconds = .{ .secs = secs };
    const epoch_day = es.getEpochDay();
    const year_day = epoch_day.calculateYearDay();
    const md = year_day.calculateMonthDay();
    const ds = es.getDaySeconds();
    const weekdays = [_][]const u8{ "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" };
    const months = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
    // 1970-01-01 was a Thursday (index 4, Sunday = 0).
    const weekday = weekdays[@intCast((@as(u64, epoch_day.day) + 4) % 7)];
    const month = months[md.month.numeric() - 1];
    return std.fmt.bufPrint(buf, "{s}, {d:0>2} {s} {d:0>4} {d:0>2}:{d:0>2}:{d:0>2} GMT", .{
        weekday, md.day_index + 1, month, year_day.year,
        ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute(),
    }) catch "";
}

/// A strong entity tag from the file size and modification time, quoted.
/// `buf` must hold at least 48 bytes. Returns an empty slice on overflow.
pub fn etag(buf: []u8, size: u64, mtime_ns: i96) []const u8 {
    const ns: u128 = if (mtime_ns > 0) @intCast(mtime_ns) else 0;
    return std.fmt.bufPrint(buf, "\"{d}-{x}\"", .{ size, ns }) catch "";
}

/// True when an `If-None-Match` header matches `etag`. Uses weak comparison
/// and accepts `*`, per RFC 7232.
pub fn etagMatches(if_none_match: []const u8, etag_value: []const u8) bool {
    const header = std.mem.trim(u8, if_none_match, " \t");
    if (header.len == 0) return false;
    var it = std.mem.splitScalar(u8, header, ',');
    while (it.next()) |part| {
        const candidate = stripWeak(std.mem.trim(u8, part, " \t"));
        if (candidate.len == 0) continue;
        if (std.mem.eql(u8, candidate, "*")) return true;
        if (std.mem.eql(u8, candidate, stripWeak(etag_value))) return true;
    }
    return false;
}

fn stripWeak(tag: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, tag, "W/")) tag[2..] else tag;
}

// ---- tests ------------------------------------------------------------------

const testing = std.testing;

fn testRoot(a: Allocator, io: Io, dir: Io.Dir) ![]u8 {
    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const n = try dir.realPath(io, &buf);
    return a.dupe(u8, buf[0..n]);
}

fn makeFile(io: Io, dir: Io.Dir, sub: []const u8, data: []const u8) !void {
    if (path.dirname(sub)) |d| try dir.createDirPath(io, d);
    try dir.writeFile(io, .{ .sub_path = sub, .data = data });
}

test "resolveWithin: traversal refused and paths normalized" {
    const a = testing.allocator;
    var threaded: Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var outside = testing.tmpDir(.{});
    defer outside.cleanup();
    const root = try testRoot(a, io, tmp.dir);
    defer a.free(root);

    try makeFile(io, outside.dir, "secret.txt", "outside");
    try makeFile(io, tmp.dir, "sub/inner.txt", "inside");

    // ".." that lands outside is refused after canonicalization.
    const escape = try path.join(a, &.{ "..", outside.sub_path[0..], "secret.txt" });
    defer a.free(escape);
    try testing.expectError(error.Outside, resolveWithin(a, io, root, escape));

    // ".." that stays inside is allowed.
    const stays = try resolveWithin(a, io, root, "sub/../sub/inner.txt");
    defer a.free(stays);
    const expected = try path.join(a, &.{ root, "sub", "inner.txt" });
    defer a.free(expected);
    try testing.expectEqualStrings(expected, stays);

    const dotdot = try resolveWithin(a, io, root, "sub/..");
    defer a.free(dotdot);
    try testing.expectEqualStrings(root, dotdot);

    // Empty request and an absolute request inside the root both resolve.
    const empty = try resolveWithin(a, io, root, "");
    defer a.free(empty);
    try testing.expectEqualStrings(root, empty);
    const abs = try path.join(a, &.{ root, "sub", "inner.txt" });
    defer a.free(abs);
    const same = try resolveWithin(a, io, root, abs);
    defer a.free(same);
    try testing.expectEqualStrings(abs, same);

    // An absolute request outside the root is refused.
    const out_root = try testRoot(a, io, outside.dir);
    defer a.free(out_root);
    const abs_out = try path.join(a, &.{ out_root, "secret.txt" });
    defer a.free(abs_out);
    try testing.expectError(error.Outside, resolveWithin(a, io, root, abs_out));
}

test "resolveWithin: a sibling whose name extends the root is outside" {
    const a = testing.allocator;
    var threaded: Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try testRoot(a, io, tmp.dir);
    defer a.free(root);
    try makeFile(io, tmp.dir, "box/keep.txt", "in");
    try makeFile(io, tmp.dir, "box2/steal.txt", "out");

    const box = try path.join(a, &.{ root, "box" });
    defer a.free(box);
    const box2 = try path.join(a, &.{ root, "box2" });
    defer a.free(box2);

    const kept = try resolveWithin(a, io, box, "keep.txt");
    defer a.free(kept);
    const want = try path.join(a, &.{ box, "keep.txt" });
    defer a.free(want);
    try testing.expectEqualStrings(want, kept);

    // "box2" shares the "box" prefix but is not inside it.
    try testing.expectError(error.Outside, resolveWithin(a, io, box, "../box2/steal.txt"));

    // The predicate agrees with the walk in both directions.
    try testing.expect(within(box, kept));
    try testing.expect(!within(box, box2));
    try testing.expect(within(root, box2));
    // Drive-relative paths are a Windows concept; on POSIX these strings are
    // ordinary names and the predicate has nothing to say about them.
    if (@import("builtin").os.tag == .windows) {
        try testing.expect(isDriveRelative("C:foo"));
        try testing.expect(!isDriveRelative("C:\\foo"));
        try testing.expect(!isDriveRelative("plain"));
    }
}

test "resolveWithin: invalid paths and missing entries" {
    const a = testing.allocator;
    var threaded: Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try testRoot(a, io, tmp.dir);
    defer a.free(root);
    try makeFile(io, tmp.dir, "plain.txt", "x");

    try testing.expectError(error.InvalidPath, resolveWithin(a, io, root, "a\x00b"));
    try testing.expectError(error.InvalidPath, resolveWithin(a, io, root, "C:foo"));
    try testing.expectError(error.NotFound, resolveWithin(a, io, root, "missing.txt"));
    try testing.expectError(error.NotADirectory, resolveWithin(a, io, root, "plain.txt/child"));

    const as_root = try path.join(a, &.{ root, "plain.txt" });
    defer a.free(as_root);
    try testing.expectError(error.NotADirectory, resolveWithin(a, io, as_root, ""));
}

test "resolveWithin: symlink to outside is refused" {
    const a = testing.allocator;
    var threaded: Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var outside = testing.tmpDir(.{});
    defer outside.cleanup();
    const root = try testRoot(a, io, tmp.dir);
    defer a.free(root);
    const out_root = try testRoot(a, io, outside.dir);
    defer a.free(out_root);
    try makeFile(io, outside.dir, "secret.txt", "outside");

    const target = try path.join(a, &.{ out_root, "secret.txt" });
    defer a.free(target);
    tmp.dir.symLink(io, target, "escape", .{}) catch |e| switch (e) {
        error.AccessDenied, error.PermissionDenied => return error.SkipZigTest,
        else => return e,
    };
    try testing.expectError(error.Outside, resolveWithin(a, io, root, "escape"));
}

test "resolveWrite: a new leaf is accepted and a symlink leaf is refused" {
    const a = testing.allocator;
    var threaded: Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var outside = testing.tmpDir(.{});
    defer outside.cleanup();
    const root = try testRoot(a, io, tmp.dir);
    defer a.free(root);
    const out_root = try testRoot(a, io, outside.dir);
    defer a.free(out_root);
    try makeFile(io, outside.dir, "secret.txt", "outside");

    const fresh = try resolveWrite(a, io, root, "new.txt");
    defer a.free(fresh);
    try testing.expect(std.mem.endsWith(u8, fresh, "new.txt"));
    const target = try path.join(a, &.{ out_root, "secret.txt" });
    defer a.free(target);
    tmp.dir.symLink(io, target, "escape.txt", .{}) catch |e| switch (e) {
        error.AccessDenied, error.PermissionDenied => return error.SkipZigTest,
        else => return e,
    };
    try testing.expectError(error.Outside, resolveWrite(a, io, root, "escape.txt"));
    // Even an existing regular file is fine; only the leaf kind matters.
    try makeFile(io, tmp.dir, "plain.txt", "x");
    const plain = try resolveWrite(a, io, root, "plain.txt");
    defer a.free(plain);
    try testing.expect(std.mem.endsWith(u8, plain, "plain.txt"));
}

test "readRange: five MiB in two ranges and the 8 MiB clamp" {
    const a = testing.allocator;
    var threaded: Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try testRoot(a, io, tmp.dir);
    defer a.free(root);

    const size: usize = 5 * 1024 * 1024;
    const body = try a.alloc(u8, size);
    defer a.free(body);
    for (body, 0..) |*b, i| b.* = @truncate(i *% 131 +% 17);
    try makeFile(io, tmp.dir, "five.bin", body);
    const p = try path.join(a, &.{ root, "five.bin" });
    defer a.free(p);

    const first = try readRange(a, io, p, 0, 3 * 1024 * 1024);
    defer a.free(first.data);
    try testing.expectEqual(@as(u64, size), first.size);
    try testing.expectEqual(false, first.eof);
    try testing.expectEqual(@as(usize, 3 * 1024 * 1024), first.data.len);
    try testing.expectEqualSlices(u8, body[0 .. 3 * 1024 * 1024], first.data);

    const second = try readRange(a, io, p, 3 * 1024 * 1024, max_read);
    defer a.free(second.data);
    try testing.expectEqual(true, second.eof);
    try testing.expectEqual(@as(usize, 2 * 1024 * 1024), second.data.len);
    try testing.expectEqualSlices(u8, body[3 * 1024 * 1024 ..], second.data);

    const at_end = try readRange(a, io, p, size, 16);
    defer a.free(at_end.data);
    try testing.expectEqual(@as(usize, 0), at_end.data.len);
    try testing.expectEqual(true, at_end.eof);

    // The cap is applied to `max`, not to the file size.
    try testing.expectEqual(@as(usize, 0), clampedReadLen(10, 20, 100));
    try testing.expectEqual(@as(usize, 10), clampedReadLen(10, 0, 100));
    try testing.expectEqual(max_read, clampedReadLen(100 * 1024 * 1024, 0, max_read + 1024));
}

test "writeAt: two parent levels created and the 32 MiB cap" {
    const a = testing.allocator;
    var threaded: Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try testRoot(a, io, tmp.dir);
    defer a.free(root);

    const p = try path.join(a, &.{ root, "one", "two", "file.txt" });
    defer a.free(p);
    const written = try writeAt(a, io, p, "hello");
    try testing.expectEqual(@as(u64, 5), written);
    const back = try Io.Dir.cwd().readFileAlloc(io, p, a, .limited(64));
    defer a.free(back);
    try testing.expectEqualStrings("hello", back);

    const big = try a.alloc(u8, max_write + 1);
    defer a.free(big);
    @memset(big, 'x');
    try testing.expectError(error.TooLarge, writeAt(a, io, p, big));

    // The cap fired before the file was touched.
    const still = try Io.Dir.cwd().readFileAlloc(io, p, a, .limited(64));
    defer a.free(still);
    try testing.expectEqualStrings("hello", still);
}

test "findJson: empty dir, unicode names, case and skip dirs" {
    const a = testing.allocator;
    var threaded: Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try testRoot(a, io, tmp.dir);
    defer a.free(root);

    {
        const empty = try findJson(a, io, root, "anything", 10, 5000);
        defer a.free(empty);
        try testing.expectEqualStrings("{\"matches\":[]}", empty);
    }

    try makeFile(io, tmp.dir, "héllo.txt", "x");
    try makeFile(io, tmp.dir, "报告.md", "x");
    try makeFile(io, tmp.dir, "Alpha.TXT", "x");
    try makeFile(io, tmp.dir, "src/alpha-two.txt", "x");
    try makeFile(io, tmp.dir, ".git/secret-alpha.txt", "x");
    try makeFile(io, tmp.dir, "node_modules/pkg/alpha-mod.txt", "x");
    try makeFile(io, tmp.dir, "zig-out/alpha-out.txt", "x");

    const ascii = try findJson(a, io, root, "ALPHA", 10, 5000);
    defer a.free(ascii);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, ascii, "\"path\":"));
    try testing.expect(std.mem.find(u8, ascii, "Alpha.TXT") != null);
    try testing.expect(std.mem.find(u8, ascii, "alpha-two.txt") != null);
    try testing.expect(std.mem.find(u8, ascii, "secret-alpha") == null);
    try testing.expect(std.mem.find(u8, ascii, "alpha-mod") == null);
    try testing.expect(std.mem.find(u8, ascii, "alpha-out") == null);

    const unicode = try findJson(a, io, root, "héllo", 10, 5000);
    defer a.free(unicode);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, unicode, "\"path\":"));
    try testing.expect(std.mem.find(u8, unicode, "héllo.txt") != null);

    try testing.expectError(error.NotFound, findJson(a, io, "no-such-root-xyz", "x", 10, 50));
    const as_file = try path.join(a, &.{ root, "héllo.txt" });
    defer a.free(as_file);
    try testing.expectError(error.NotADirectory, findJson(a, io, as_file, "x", 10, 50));

    const no_query = try findJson(a, io, root, "", 10, 5000);
    defer a.free(no_query);
    try testing.expectEqualStrings("{\"matches\":[]}", no_query);
}

test "findJson: 2000 entries, result cap and deadline" {
    const a = testing.allocator;
    var threaded: Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try testRoot(a, io, tmp.dir);
    defer a.free(root);

    try tmp.dir.createDirPath(io, "many");
    var name_buf: [64]u8 = undefined;
    for (0..2000) |i| {
        const name = try std.fmt.bufPrint(&name_buf, "many/entry-{d:0>4}.txt", .{i});
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = "x" });
    }

    // 2000 entries are walked without recursion blow-up; all misses.
    const miss = try findJson(a, io, root, "zzz-no-match", 50, 60_000);
    defer a.free(miss);
    try testing.expectEqualStrings("{\"matches\":[]}", miss);

    // `max` wins over the 2000 candidates.
    const five = try findJson(a, io, root, "entry", 5, 60_000);
    defer a.free(five);
    try testing.expectEqual(@as(usize, 5), std.mem.count(u8, five, "\"path\":"));

    // `max_find` caps a request for more.
    const capped = try findJson(a, io, root, "entry", 1000, 60_000);
    defer a.free(capped);
    try testing.expectEqual(max_find, std.mem.count(u8, capped, "\"path\":"));

    // A zero budget stops before the first entry.
    const late = try findJson(a, io, root, "entry", 5, 0);
    defer a.free(late);
    try testing.expectEqualStrings("{\"matches\":[]}", late);

    // The scan cap stops after N entries even when every entry matches.
    try tmp.dir.createDirPath(io, "scan");
    for (0..30) |i| {
        const name = try std.fmt.bufPrint(&name_buf, "scan/hit-{d:0>2}.txt", .{i});
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = "x" });
    }
    const scan_root = try path.join(a, &.{ root, "scan" });
    defer a.free(scan_root);
    const capped_walk = try findWalk(a, io, scan_root, "hit-", 200, 60_000, 10);
    defer a.free(capped_walk);
    try testing.expectEqual(@as(usize, 10), std.mem.count(u8, capped_walk, "\"path\":"));

    // Without the cap the same walk finds all 30.
    const full_walk = try findJson(a, io, scan_root, "hit-", 200, 60_000);
    defer a.free(full_walk);
    try testing.expectEqual(@as(usize, 30), std.mem.count(u8, full_walk, "\"path\":"));
}

test "json string escaping" {
    var buf: [128]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    try writeJsonString(&w, "a\"b\\c\nd\te\x01\x1f");
    try testing.expectEqualStrings("\"a\\\"b\\\\c\\nd\\te\\u0001\\u001f\"", w.buffered());
    try testing.expectEqual(@as(usize, 0), Io.Writer.fixed(&buf).end);
}

test "httpDate, etag and etagMatches" {
    var buf: [48]u8 = undefined;
    try testing.expectEqualStrings("Sun, 06 Nov 1994 08:49:37 GMT", httpDate(&buf, 784111777));
    try testing.expectEqualStrings("Thu, 01 Jan 1970 00:00:00 GMT", httpDate(&buf, 0));
    try testing.expectEqualStrings("Tue, 19 Jan 2038 03:14:07 GMT", httpDate(&buf, 2147483647));
    try testing.expectEqualStrings("Thu, 01 Jan 1970 00:00:00 GMT", httpDate(&buf, -5));

    var tag_buf: [48]u8 = undefined;
    const tag = etag(&tag_buf, 1234, 0x1a2b);
    try testing.expectEqualStrings("\"1234-1a2b\"", tag);
    try testing.expect(etagMatches(tag, tag));
    try testing.expect(etagMatches("\"other\", W/\"1234-1a2b\"", tag));
    try testing.expect(etagMatches("*", tag));
    try testing.expect(!etagMatches("", tag));
    try testing.expect(!etagMatches("\"1234-ffff\"", tag));
}
