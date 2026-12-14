//! The `skill` tool: the model loads one installed skill into the
//! conversation for the current task, without a second loader. The body is
//! `skills.render` — the same text `/<name>` injects — so a skill has one
//! body and one file list. The skill id is gated as the rule's resource
//! (`skill(<id>)`), so a deny rule blocks the call before anything is read.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const json = @import("json.zig");
const util = @import("util.zig");
const tools = @import("tools.zig");
const skills = @import("skills.zig");

pub const name = "skill";

pub const schema =
    \\{"name":"skill","description":"Load one installed skill's instructions into this conversation for the current task. Pass a skill id from the <skills> section of the prompt.","input_schema":{"type":"object","properties":{"name":{"type":"string","description":"the skill id"}},"required":["name"]}}
;

/// The tool call's one-line preview next to the call in a transcript.
pub fn preview(a: Allocator, input: json.Value) []const u8 {
    _ = a;
    return json.str(input, "name");
}

/// The refusal for a name that is not in the advertised list; it names a few
/// valid ids so the model can correct itself in one step.
pub fn unknown(a: Allocator, registry: *const skills.Registry, wanted: []const u8) tools.Output {
    if (registry.list.items.len == 0) {
        return .errFmt(a, "unknown skill \"{s}\": no skills are installed", .{wanted});
    }
    var b: std.ArrayList(u8) = .empty;
    b.print(a, "unknown skill \"{s}\". Installed: ", .{wanted}) catch
        return .{ .content = "unknown skill", .is_error = true };
    for (registry.list.items, 0..) |sk, i| {
        if (i >= 5) {
            b.print(a, ", and {d} more", .{registry.list.items.len - 5}) catch {};
            break;
        }
        b.print(a, "{s}{s}", .{ if (i > 0) ", " else "", sk.name }) catch break;
    }
    return .{ .content = b.items, .is_error = true };
}

/// Runs on the main thread (the registry is main-thread state); reading one
/// SKILL.md and its folder is the same work `/<name>` does.
pub fn run(a: Allocator, io: Io, registry: *const skills.Registry, input: json.Value) tools.Output {
    const wanted = util.trimSpace(json.str(input, "name"));
    const sk = registry.find(wanted) orelse return unknown(a, registry, wanted);
    const body = skills.render(a, io, sk.*) catch |x| return switch (x) {
        error.OutOfMemory => .{ .content = "out of memory", .is_error = true },
        error.Unreadable => .errFmt(a, "cannot read skill \"{s}\" ({s})", .{ sk.name, sk.path }),
    };
    return .{ .content = std.fmt.allocPrint(a, "Loaded skill \"{s}\". Follow its instructions for this task.\n\n{s}", .{ sk.name, body }) catch body };
}

const testing = std.testing;

test "loads a skill and lists valid names for an unknown one" {
    var threaded: Io.Threaded = .init(testing.allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const rel = "demo/SKILL.md";
    try tmp.dir.createDirPath(io, "demo");
    try tmp.dir.writeFile(io, .{ .sub_path = rel, .data = "---\nname: demo\ndescription: a demo\n---\nFollow these steps.\n" });
    const path = try tmp.dir.realPathFileAlloc(io, rel, a);
    const dir = try tmp.dir.realPathFileAlloc(io, "demo", a);

    var registry: skills.Registry = .{};
    try registry.list.append(a, .{ .name = "demo", .description = "a demo", .dir = dir, .path = path });

    const ok = run(a, io, &registry, try json.parse(a, "{\"name\":\"demo\"}"));
    try testing.expect(!ok.is_error);
    try testing.expect(std.mem.startsWith(u8, ok.content, "Loaded skill \"demo\"."));
    try testing.expect(std.mem.find(u8, ok.content, "Follow these steps.") != null);

    const bad = run(a, io, &registry, try json.parse(a, "{\"name\":\"missing\"}"));
    try testing.expect(bad.is_error);
    try testing.expect(std.mem.find(u8, bad.content, "unknown skill \"missing\"") != null);
    try testing.expect(std.mem.find(u8, bad.content, "demo") != null);

    var empty: skills.Registry = .{};
    const none = run(a, io, &empty, try json.parse(a, "{\"name\":\"demo\"}"));
    try testing.expect(none.is_error);
    try testing.expect(std.mem.find(u8, none.content, "no skills are installed") != null);
}
