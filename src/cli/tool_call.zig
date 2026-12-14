//! One tool call in the transcript: a single line while closed, its output
//! while open. A closed line still carries the failure, because a fold must
//! never hide why a call went wrong.

const std = @import("std");
const oi = @import("oi");
const scr = @import("screen.zig");

const Allocator = std.mem.Allocator;
const util = oi.util;

/// Output lines kept under an open call; the rest are counted.
pub const max_lines = 200;

pub const Call = struct {
    name: []const u8,
    /// The one-line argument `dispatch.preview` made for this call.
    preview: []const u8,
    running: bool = false,
    failed: bool = false,
    /// An `agent` call: a diamond mark and its sub-agent's status line.
    agent: bool = false,
    status: []const u8 = "",
    /// Output; only the failure reason is read while closed.
    result: []const u8 = "",
    /// Spinner frame while the call runs.
    spinner: []const u8 = "",
};

const bold = "\x1b[1m";
const dim = "\x1b[2m";
const reset = "\x1b[0m";
const ok = "\x1b[32m";
const bad = "\x1b[31m";
const live = "\x1b[33m";

/// `● bash · git status --porcelain`, with the live status or the failure
/// reason at the end. Never more than `width` columns, so a closed call
/// costs exactly one row.
pub fn line(a: Allocator, c: Call, width: i32) []const u8 {
    var b: std.ArrayList(u8) = .empty;
    const glyph = if (c.agent) "◆" else "●";
    if (c.running) {
        b.print(a, "{s}{s}{s}", .{ live, c.spinner, reset }) catch return "";
    } else b.print(a, "{s}{s}{s}", .{ if (c.failed) bad else ok, glyph, reset }) catch return "";
    b.print(a, " " ++ bold ++ "{s}" ++ reset, .{c.name}) catch return "";

    // The reason a call failed stays on the closed line; the preview yields
    // room to it instead of the other way round.
    var tail: []const u8 = "";
    var tail_color: []const u8 = dim;
    if (c.failed) {
        tail = failure(a, c.result);
        tail_color = bad;
    } else if (c.running) {
        if (c.status.len > 0) {
            tail = c.status;
            tail_color = "\x1b[35m";
        } else tail = "running…";
    } else if (c.agent and c.status.len > 0) {
        // A finished agent keeps its summary: calls, tokens, cost.
        tail = c.status;
    }

    // `● name · preview · tail`: the arguments get their own separator, as in
    // `bash · git status --porcelain`.
    const base = 2 + scr.strWidth(c.name);
    var tail_w: i32 = 0;
    if (tail.len > 0 and width > base + 6) {
        const keep: i32 = if (c.failed) 0 else 6;
        const budget = @max(width - base - 3 - keep, 4);
        tail = scr.fit(a, util.firstLine(tail, 200), budget);
        tail_w = 3 + scr.strWidth(tail);
    }
    const preview_w = if (width - base - tail_w - 3 >= 6) width - base - tail_w - 3 else 0;
    if (preview_w > 0) {
        const preview = scr.fit(a, util.firstLine(c.preview, 300), preview_w);
        if (preview.len > 0) b.print(a, " · " ++ dim ++ "{s}" ++ reset, .{preview}) catch {};
    }
    if (tail.len > 0) b.print(a, " · {s}{s}" ++ reset, .{ tail_color, tail }) catch {};
    return b.toOwnedSlice(a) catch "";
}

/// The output under an open call, marked `⎿` on its first line.
pub fn body(a: Allocator, result: []const u8, failed: bool, limit: usize) []const u8 {
    const text = util.trimSpace(result);
    if (text.len == 0) return "";
    var out: std.ArrayList(u8) = .empty;
    const color = if (failed) bad else dim;
    var it = std.mem.splitScalar(u8, text, '\n');
    var i: usize = 0;
    while (i < limit) : (i += 1) {
        const raw = it.next() orelse break;
        out.print(a, "\n{s}  {s} {s}" ++ reset, .{ color, if (i == 0) "⎿" else " ", std.mem.trimEnd(u8, raw, "\r") }) catch break;
    }
    var rest: usize = 0;
    while (it.next()) |_| rest += 1;
    if (rest > 0) out.print(a, "\n" ++ dim ++ "    … {d} more line{s}" ++ reset, .{ rest, if (rest == 1) "" else "s" }) catch {};
    return out.toOwnedSlice(a) catch "";
}

/// Whether the block costs one row at `width`; the test for every closed line.
fn oneRow(l: []const u8, width: i32) !bool {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var rows: std.ArrayList([]scr.Cell) = .empty;
    try scr.layoutAnsi(arena.allocator(), &rows, l, width, 2, .{});
    return rows.items.len == 1;
}

/// Why a call failed: its exit code for a shell call, else the first line of
/// the error. Never empty, so a failed call cannot look like an empty one.
pub fn failure(a: Allocator, result: []const u8) []const u8 {
    if (std.mem.findLast(u8, result, "[exit code ")) |i| {
        const rest = result[i + "[exit code ".len ..];
        const end = std.mem.indexOfAny(u8, rest, "] ·") orelse rest.len;
        const code = rest[0..end];
        if (code.len > 0 and code.len <= 4) return std.fmt.allocPrint(a, "exit {s}", .{code}) catch "";
    }
    var it = std.mem.splitScalar(u8, result, '\n');
    while (it.next()) |raw| {
        const l = util.trimSpace(raw);
        if (l.len > 0) return util.firstLine(l, 160);
    }
    return "failed";
}

test "a closed call is one line with its argument" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const l = line(a, .{ .name = "bash", .preview = "git status --porcelain" }, 80);
    try std.testing.expectEqualStrings("\x1b[32m●\x1b[0m \x1b[1mbash\x1b[0m · \x1b[2mgit status --porcelain\x1b[0m", l);
    try std.testing.expect(std.mem.indexOfScalar(u8, l, '\n') == null);
}

test "a failure keeps its exit code on the closed line" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const l = line(a, .{ .name = "bash", .preview = "false", .failed = true, .result = "boom\n[exit code 2 · 0.1s]" }, 80);
    try std.testing.expect(std.mem.indexOf(u8, l, "exit 2") != null);
    try std.testing.expect(std.mem.indexOf(u8, l, "\x1b[31m●") != null);
}

test "a denial stays visible on the closed line" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const l = line(arena.allocator(), .{ .name = "bash", .preview = "rm -rf /", .failed = true, .result = "permission denied: the user denied this call" }, 60);
    try std.testing.expect(std.mem.indexOf(u8, l, "permission denied") != null);
    try std.testing.expect(try oneRow(l, 60));
}

test "a running call shows the spinner and never wraps" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const l = line(a, .{ .name = "bash", .preview = "npm test", .running = true, .spinner = "⠹" }, 30);
    try std.testing.expect(std.mem.indexOf(u8, l, "⠹") != null);
    try std.testing.expect(std.mem.indexOf(u8, l, "running…") != null);
    try std.testing.expect(try oneRow(l, 30));
}

test "an agent call keeps its diamond" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const l = line(arena.allocator(), .{ .name = "agent", .preview = "explore · auth flow", .agent = true, .running = true, .status = "explore · 2 calls · read src/auth.zig", .spinner = "⠙" }, 80);
    try std.testing.expect(std.mem.indexOf(u8, l, "explore · 2 calls") != null);
}

test "the open body marks its first line and counts the rest" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const b = body(arena.allocator(), "one\ntwo\nthree", false, 2);
    try std.testing.expectEqualStrings("\n\x1b[2m  ⎿ one\x1b[0m\n\x1b[2m    two\x1b[0m\n\x1b[2m    … 1 more line\x1b[0m", b);
}
