//! The `session_rename` tool: the model gives a session a new title, the
//! name the session list and clients show. A call on another session is
//! refused unless it is a session of this project, so one workspace cannot
//! rename another's work. No approval is asked (OpenCode does not ask
//! either); a `deny session_rename` rule still blocks the call in the gate.

const std = @import("std");
const Allocator = std.mem.Allocator;
const json = @import("json.zig");
const util = @import("util.zig");
const tools = @import("tools.zig");
const Kernel = @import("Kernel.zig");
const Scope = @import("Scope.zig");
const title = @import("title.zig");

pub const name = "session_rename";

pub const schema =
    \\{"name":"session_rename","description":"Rename a session. The title is what the session list and clients show. Defaults to the current session; another session must belong to this project.","input_schema":{"type":"object","properties":{"title":{"type":"string","description":"the new title"},"session":{"type":"string","description":"session id (default: this session)"}},"required":["title"]}}
;

/// The tool call's one-line preview next to the call in a transcript.
pub fn preview(a: Allocator, input: json.Value) []const u8 {
    _ = a;
    return util.firstLine(json.str(input, "title"), 120);
}

/// Runs on the main thread: the store and the title update are main-thread
/// state (`Kernel`'s threading note).
pub fn run(k: *Kernel, a: Allocator, s: *const Scope, input: json.Value) tools.Output {
    const new_title = util.trimSpace(json.str(input, "title"));
    if (new_title.len == 0) return .{ .content = "title must not be empty", .is_error = true };

    const want = util.trimSpace(json.str(input, "session"));
    var target: []const u8 = s.sid;
    if (want.len > 0 and !std.mem.eql(u8, want, s.sid)) {
        const info = (k.store.getSession(a, want) catch return .{ .content = "cannot read the session list", .is_error = true }) orelse
            return .errFmt(a, "no session \"{s}\" in this project", .{want});
        if (!std.mem.eql(u8, info.cwd, s.cwd)) {
            return .errFmt(a, "session {s} belongs to another project ({s}); this session works in {s}", .{ info.id, info.cwd, s.cwd });
        }
        target = info.id;
    }
    if (target.len == 0) return .{ .content = "no session to rename", .is_error = true };
    if (!k.store.renameSession(target, new_title)) {
        return .errFmt(a, "cannot rename session {s}: no such session", .{target});
    }
    // clients keep the title they show in step with the store
    title.announce(k, target, new_title);
    return .{ .content = std.fmt.allocPrint(a, "Renamed session {s} to \"{s}\"", .{ target, new_title }) catch "session renamed" };
}

const testing = std.testing;

test "renames this session and a project session, refuses another project's" {
    var threaded: std.Io.Threaded = .init(testing.allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cwd = try tmp.dir.realPathFileAlloc(io, ".", a);
    try tmp.dir.writeFile(io, .{ .sub_path = "mock.jsonl", .data = "{\"text\":\"ok\"}\n" });
    var env = std.process.Environ.Map.init(a);
    try env.put("OI_OFFLINE", "1");
    var diag: Kernel.Diagnostic = .{};
    const k = try Kernel.open(testing.allocator, io, &env, .{
        .cwd = cwd,
        .data_dir = cwd,
        .db_path = ":memory:",
        .provider = "mock",
        .mock_script = try util.join(a, &.{ cwd, "mock.jsonl" }),
        .no_plugins = true,
        .sandbox = .off,
    }, &diag);
    defer k.close();

    const sid = try k.newSession(a);
    const s = try Scope.create(k, .{ .sid = sid });
    defer s.release();

    const empty = run(k, a, s, try json.parse(a, "{\"title\":\"   \"}"));
    try testing.expect(empty.is_error);
    try testing.expectEqualStrings("title must not be empty", empty.content);

    const here = run(k, a, s, try json.parse(a, "{\"title\":\"  Build the parser  \"}"));
    try testing.expect(!here.is_error);
    try testing.expect(std.mem.endsWith(u8, here.content, " to \"Build the parser\""));
    try testing.expectEqualStrings("Build the parser", (try k.store.getSession(a, sid)).?.title);

    // another session of this project (what the session list shows)
    const sibling = try k.store.createSession(a, cwd, .{});
    const other = run(k, a, s, try json.parse(a, try std.fmt.allocPrint(a, "{{\"title\":\"Sibling\",\"session\":\"{s}\"}}", .{sibling})));
    try testing.expect(!other.is_error);
    const listed = try k.store.listSessions(a, 10);
    var listed_title: []const u8 = "";
    for (listed) |info| {
        if (std.mem.eql(u8, info.id, sibling)) listed_title = info.title;
    }
    try testing.expectEqualStrings("Sibling", listed_title);

    const elsewhere = try k.store.createSession(a, try util.join(a, &.{ cwd, "other" }), .{});
    const refused = run(k, a, s, try json.parse(a, try std.fmt.allocPrint(a, "{{\"title\":\"Wrong\",\"session\":\"{s}\"}}", .{elsewhere})));
    try testing.expect(refused.is_error);
    try testing.expect(std.mem.find(u8, refused.content, "another project") != null);
}
