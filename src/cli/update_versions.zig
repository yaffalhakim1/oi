//! The versioned install layout:
//!
//!   <root>\oi.exe              the stable launcher
//!   <root>\current.txt         the version to run
//!   <root>\versions\oi-<v>.exe real builds
//!
//! An update writes a new version file and flips the pointer, so no file that a
//! process runs is ever replaced.

const std = @import("std");
const oi = @import("oi");
const util = oi.util;
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Layout = struct {
    root: []const u8,
    current: []const u8,
};

/// The layout of the running install, or null for the old single-file layout.
pub fn detect(a: Allocator, io: Io) ?Layout {
    const exe = std.process.executablePathAlloc(io, a) catch return null;
    const root = rootOf(exe) orelse return null;
    return .{ .root = root, .current = readCurrent(a, io, root) orelse "" };
}

/// `<root>` when the running file is `<root>/versions/oi-<v>.exe`.
pub fn rootOf(exe: []const u8) ?[]const u8 {
    const dir = std.fs.path.dirname(exe) orelse return null;
    if (!std.mem.eql(u8, std.fs.path.basename(dir), "versions")) return null;
    return std.fs.path.dirname(dir) orelse null;
}

pub fn readCurrent(a: Allocator, io: Io, root: []const u8) ?[]const u8 {
    const path = std.fs.path.join(a, &.{ root, "current.txt" }) catch return null;
    const text = util.readFile(a, io, path, 64) orelse return null;
    const v = std.mem.trim(u8, text, " \t\r\n");
    return if (v.len == 0) null else v;
}

/// Writes `versions/oi-<ver>.exe` through a `.part` file, so a crash never
/// leaves a half-written build under a real name.
pub fn installVersion(a: Allocator, io: Io, root: []const u8, ver: []const u8, bytes: []const u8) !void {
    const dir = Io.Dir.cwd();
    const versions = try std.fs.path.join(a, &.{ root, "versions" });
    dir.createDirPath(io, versions) catch {};
    const name = try std.fmt.allocPrint(a, "oi-{s}.exe", .{ver});
    const part_name = try std.fmt.allocPrint(a, "oi-{s}.exe.part", .{ver});
    const final = try std.fs.path.join(a, &.{ versions, name });
    const part = try std.fs.path.join(a, &.{ versions, part_name });
    try dir.writeFile(io, .{ .sub_path = part, .data = bytes, .flags = .{ .permissions = .executable_file } });
    try dir.rename(part, dir, final, io);
}

/// Points `current.txt` at `ver` through a temp file and a rename.
pub fn setCurrent(a: Allocator, io: Io, root: []const u8, ver: []const u8) !void {
    const path = try std.fs.path.join(a, &.{ root, "current.txt" });
    const tmp = try std.fmt.allocPrint(a, "{s}.tmp", .{path});
    try util.writeFile(io, tmp, try std.fmt.allocPrint(a, "{s}\n", .{ver}));
    try Io.Dir.cwd().rename(tmp, Io.Dir.cwd(), path, io);
}

/// Deletes version files other than the current one and the running file. A
/// busy file is skipped and removed on a later run.
pub fn cleanup(a: Allocator, io: Io, root: []const u8) void {
    const current = readCurrent(a, io, root) orelse "";
    const self = std.process.executablePathAlloc(io, a) catch "";
    const me = std.fs.path.basename(self);
    const keep = std.fmt.allocPrint(a, "oi-{s}.exe", .{current}) catch "";
    const versions = std.fs.path.join(a, &.{ root, "versions" }) catch return;
    var d = Io.Dir.cwd().openDir(io, versions, .{ .iterate = true }) catch return;
    defer d.close(io);
    var it = d.iterate();
    while (it.next(io) catch null) |e| {
        if (e.kind == .directory) continue;
        if (std.mem.eql(u8, e.name, me)) continue;
        if (std.mem.eql(u8, e.name, keep)) continue;
        if (!std.mem.startsWith(u8, e.name, "oi-")) continue;
        const path = std.fs.path.join(a, &.{ versions, e.name }) catch continue;
        Io.Dir.cwd().deleteFile(io, path) catch {};
    }
}

/// The launcher path for a process running a version file.
pub fn launcherFor(a: Allocator, io: Io, exe: []const u8) ?[]const u8 {
    const root = rootOf(exe) orelse return null;
    const path = std.fs.path.join(a, &.{ root, "oi.exe" }) catch return null;
    const st = Io.Dir.cwd().statFile(io, path, .{}) catch return null;
    return if (st.kind == .file) path else null;
}

test "a version file names its install root" {
    const root = rootOf("C:\\oi\\versions\\oi-0.6.16.exe").?;
    try std.testing.expectEqualStrings("C:\\oi", root);
    try std.testing.expectEqual(@as(?[]const u8, null), rootOf("C:\\oi\\oi.exe"));
}

test "installing a version writes the file and flips the pointer" {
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
    try installVersion(a, io, root, "0.6.16", "binary");
    try setCurrent(a, io, root, "0.6.16");
    try std.testing.expectEqualStrings("0.6.16", readCurrent(a, io, root).?);
    const file = try std.fs.path.join(a, &.{ root, "versions", "oi-0.6.16.exe" });
    const data = try Io.Dir.cwd().readFileAlloc(io, file, a, .limited(32));
    try std.testing.expectEqualStrings("binary", data);
}
