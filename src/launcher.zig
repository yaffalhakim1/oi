//! The installed `oi.exe`: a small stable launcher. Real builds live in
//! `versions\oi-<version>.exe` beside it, and `current.txt` names the one to
//! run. An update writes a new version file and flips the pointer, so the file
//! users start is never a file the update replaces.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    const self = std.process.executablePathAlloc(io, arena) catch return 1;
    const dir = std.fs.path.dirname(self) orelse ".";
    const target = resolve(arena, io, dir) orelse {
        std.debug.print("oi: no build found in {s}/versions\n", .{dir});
        return 1;
    };
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.append(arena, target);
    if (args.len > 1) try argv.appendSlice(arena, args[1..]);
    var child = std.process.spawn(io, .{
        .argv = argv.items,
        .stdin = .inherit,
        .stdout = .inherit,
        .stderr = .inherit,
    }) catch |e| {
        std.debug.print("oi: cannot start {s}: {s}\n", .{ target, @errorName(e) });
        return 1;
    };
    const term = child.wait(io) catch return 1;
    return switch (term) {
        .exited => |code| @intCast(@min(code, 255)),
        else => 1,
    };
}

/// The version named by `current.txt`, else the newest `versions/oi-*.exe`.
fn resolve(a: Allocator, io: Io, dir: []const u8) ?[]const u8 {
    const pointer = std.fs.path.join(a, &.{ dir, "current.txt" }) catch return null;
    if (Io.Dir.cwd().readFileAlloc(io, pointer, a, .limited(64))) |text| {
        const ver = std.mem.trim(u8, text, " \t\r\n");
        if (ver.len > 0) {
            if (versionPath(a, io, dir, ver)) |path| return path;
        }
    } else |_| {}
    return newest(a, io, dir);
}

fn versionPath(a: Allocator, io: Io, dir: []const u8, ver: []const u8) ?[]const u8 {
    const name = std.fmt.allocPrint(a, "oi-{s}.exe", .{ver}) catch return null;
    const path = std.fs.path.join(a, &.{ dir, "versions", name }) catch return null;
    const st = Io.Dir.cwd().statFile(io, path, .{}) catch return null;
    if (st.kind != .file) return null;
    return path;
}

fn newest(a: Allocator, io: Io, dir: []const u8) ?[]const u8 {
    const versions = std.fs.path.join(a, &.{ dir, "versions" }) catch return null;
    var d = Io.Dir.cwd().openDir(io, versions, .{ .iterate = true }) catch return null;
    defer d.close(io);
    var best: []const u8 = "";
    var best_path: ?[]const u8 = null;
    var it = d.iterate();
    while (it.next(io) catch null) |e| {
        if (e.kind == .directory) continue;
        if (!std.mem.startsWith(u8, e.name, "oi-")) continue;
        if (!std.mem.endsWith(u8, e.name, ".exe")) continue;
        const ver = e.name[3 .. e.name.len - 4];
        if (best.len == 0 or newer(ver, best)) {
            const name = a.dupe(u8, e.name) catch continue;
            // e.name is owned by the iterator and dies with the next entry.
            best = a.dupe(u8, ver) catch continue;
            best_path = std.fs.path.join(a, &.{ versions, name }) catch null;
        }
    }
    return best_path;
}

/// Numeric compare; a leading v and any suffix are ignored.
fn newer(a: []const u8, b: []const u8) bool {
    var x = a;
    var y = b;
    if (x.len > 0 and x[0] == 'v') x = x[1..];
    if (y.len > 0 and y[0] == 'v') y = y[1..];
    var xi = std.mem.splitScalar(u8, x, '.');
    var yi = std.mem.splitScalar(u8, y, '.');
    while (true) {
        const xn = xi.next();
        const yn = yi.next();
        if (xn == null and yn == null) return false;
        const xv = number(xn orelse "0");
        const yv = number(yn orelse "0");
        if (xv != yv) return xv > yv;
    }
}

fn number(s: []const u8) usize {
    var end: usize = 0;
    while (end < s.len and std.ascii.isDigit(s[end])) end += 1;
    return std.fmt.parseInt(usize, s[0..end], 10) catch 0;
}

test "a dotted version compares by number" {
    try std.testing.expect(newer("0.6.16", "0.6.15"));
    try std.testing.expect(newer("0.10.0", "0.9.9"));
    try std.testing.expect(!newer("0.6.15", "0.6.16"));
    try std.testing.expect(!newer("1.0.0", "1.0.0"));
}

test "the launcher picks the pointer, else the newest file" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var threaded: Io.Threaded = .init(gpa, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    try tmp.dir.createDirPath(io, "versions");
    try tmp.dir.writeFile(io, .{ .sub_path = "versions/oi-0.6.15.exe", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = "versions/oi-0.6.16.exe", .data = "" });
    try std.testing.expectEqualStrings(
        try std.fs.path.join(a, &.{ root, "versions", "oi-0.6.16.exe" }),
        resolve(a, io, root).?,
    );
    try tmp.dir.writeFile(io, .{ .sub_path = "current.txt", .data = "0.6.15\n" });
    try std.testing.expectEqualStrings(
        try std.fs.path.join(a, &.{ root, "versions", "oi-0.6.15.exe" }),
        resolve(a, io, root).?,
    );
}
