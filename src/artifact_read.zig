//! Read and list actions for the artifact tool. Output is model-facing text:
//! metadata, versions, review history, comments and numbered content.

const std = @import("std");
const Allocator = std.mem.Allocator;
const json = @import("json.zig");
const Kernel = @import("Kernel.zig");
const Scope = @import("Scope.zig");
const tools = @import("tools.zig");
const artifacts = @import("artifacts.zig");
const store = @import("artifact_store.zig");
const feedback = @import("artifact_feedback.zig");
const format = @import("artifact_format.zig");

pub const Result = struct {
    content: []const u8,
    is_error: bool = false,
};

fn fail(a: Allocator, comptime fmt: []const u8, args: anytype) Result {
    return .{ .content = std.fmt.allocPrint(a, fmt, args) catch fmt, .is_error = true };
}

fn errText(e: store.Error) []const u8 {
    return switch (e) {
        error.Invalid => "invalid artifact input",
        error.NotFound => "artifact or version not found",
        error.Conflict => "artifact conflict",
        error.TooLarge => "artifact content is too large",
        error.OutOfMemory => "out of memory",
        else => "artifact storage error",
    };
}

fn belongsToSession(s: *const Scope, root_session_id: []const u8) bool {
    return std.mem.eql(u8, root_session_id, @constCast(s).root().sid);
}

fn appendNumberedContent(a: Allocator, b: *std.ArrayList(u8), data: []const u8, start_line: i64, end_line: i64) Allocator.Error!void {
    const total = artifacts.lineCount(data);
    const start: usize = @intCast(@max(@as(i64, 1), start_line));
    const end: usize = if (end_line > 0) @intCast(@min(end_line, @as(i64, @intCast(total)))) else total;
    if (start > total or start > end) {
        try b.print(a, "\n[no lines in range {d}-{d}; content has {d} lines]", .{ start, end, total });
        return;
    }
    try b.print(a, "\nContent ({d} lines):", .{total});
    var it = std.mem.splitScalar(u8, data, '\n');
    var line_no: usize = 0;
    var last_shown: usize = start - 1;
    var truncated = false;
    while (it.next()) |line| {
        line_no += 1;
        if (line_no < start) continue;
        if (line_no > end) break;
        const entry = std.fmt.allocPrint(a, "\n{d:>4}: {s}", .{ line_no, line }) catch {
            truncated = true;
            break;
        };
        if (b.items.len + entry.len + 120 > tools.max_output) {
            truncated = true;
            break;
        }
        try b.appendSlice(a, entry);
        last_shown = line_no;
    }
    if (last_shown < start) {
        try b.appendSlice(a, "\n[content omitted: output budget is used by metadata and comments]");
    } else if (truncated or last_shown < end) {
        try b.print(a, "\n[showing lines {d}-{d} of {d}; call artifact read with id and line_start={d} for more]", .{ start, last_shown, total, last_shown + 1 });
    }
}

pub fn read(k: *Kernel, a: Allocator, s: *const Scope, input: json.Value) Result {
    const id = json.str(input, "id");
    if (id.len == 0) return fail(a, "id is required for read", .{});
    const art = store.get(k.store.db, a, id) catch |e| return fail(a, "{s}", .{errText(e)});
    if (!belongsToSession(s, art.root_session_id)) return fail(a, "artifact {s} is not in this session", .{id});
    const wanted = json.intOr(input, "version", 0);
    const version = if (wanted > 0) wanted else art.current_version;
    const v = store.getVersion(k.store.db, a, art.id, version) catch |e| return fail(a, "{s}", .{errText(e)});
    const versions = feedback.allVersions(k.store.db, a, art.id) catch |e| return fail(a, "{s}", .{errText(e)});
    const comments = feedback.allComments(k.store.db, a, art.id) catch |e| return fail(a, "{s}", .{errText(e)});
    const reviews = feedback.listReviews(k.store.db, a, art.id) catch |e| return fail(a, "{s}", .{errText(e)});
    var b: std.ArrayList(u8) = .empty;
    format.writeArtifactLine(a, &b, art) catch return fail(a, "out of memory", .{});
    b.print(a, "\nmedia_type {s} size {d} summary {f}", .{ v.media_type, v.size, json.fmtString(v.summary) }) catch {};
    const version_cap: usize = 50;
    b.appendSlice(a, "\nVersions:") catch {};
    const shown_versions = @min(versions.len, version_cap);
    for (versions[0..shown_versions]) |ver| {
        b.print(a, "\n  v{d} {s} {d} bytes {f} by {s}", .{ ver.version, ver.media_type, ver.size, json.fmtString(ver.summary), ver.created_by }) catch {};
    }
    if (versions.len > shown_versions) b.print(a, "\n  ... {d} older versions omitted", .{versions.len - shown_versions}) catch {};
    const latest: ?artifacts.Review = feedback.latestReview(k.store.db, a, art.id, 0) catch null;
    if (latest) |rv| {
        b.appendSlice(a, "\nLatest review: ") catch {};
        format.writeReview(a, &b, rv) catch {};
    } else b.appendSlice(a, "\nLatest review: none") catch {};
    if (reviews.len > 0) {
        const review_cap: usize = 50;
        const skipped = reviews.len - @min(reviews.len, review_cap);
        b.appendSlice(a, "\nReview history:") catch {};
        if (skipped > 0) b.print(a, "\n  ... {d} older reviews omitted", .{skipped}) catch {};
        for (reviews[skipped..]) |rv| {
            b.appendSlice(a, "\n  ") catch {};
            format.writeReview(a, &b, rv) catch {};
        }
    }
    format.appendCommentSection(a, &b, "Comments (all versions)", comments, 10_000, true) catch {};
    b.print(a, "\n\nSelected version: v{d} ({d} bytes, {s})", .{ v.version, v.size, v.media_type }) catch {};
    if (art.kind == .image) {
        b.appendSlice(a, "\n[binary image content; use the content endpoint or an image viewer]") catch {};
    } else {
        const vc = store.versionContent(k.store.db, k.io, a, k.cfg.data_dir, art.id, v.version) catch |e| return fail(a, "{s}", .{errText(e)});
        appendNumberedContent(a, &b, vc.data, json.intOr(input, "line_start", 0), json.intOr(input, "line_end", 0)) catch return fail(a, "out of memory", .{});
    }
    return .{ .content = b.items };
}

pub fn list(k: *Kernel, a: Allocator, s: *const Scope, input: json.Value) Result {
    const raw_limit = json.intOr(input, "limit", 50);
    const limit: usize = @intCast(std.math.clamp(raw_limit, 1, 200));
    const res = store.list(k.store.db, a, .{ .session = s.sid, .limit = limit }) catch |e| return fail(a, "{s}", .{errText(e)});
    if (res.items.len == 0) return .{ .content = "No artifacts in this session. Use action create to make one." };
    var b: std.ArrayList(u8) = .empty;
    var n: usize = 0;
    for (res.items) |art| {
        if (n >= limit) break;
        b.appendSlice(a, "\n- ") catch return fail(a, "out of memory", .{});
        format.writeArtifactLine(a, &b, art) catch return fail(a, "out of memory", .{});
        if (art.version.summary.len > 0) b.print(a, " summary {f}", .{json.fmtString(art.version.summary)}) catch {};
        n += 1;
    }
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(a, "Artifacts in this session (newest first). Use action read with an id to fetch versions, comments, reviews and content.") catch {};
    out.appendSlice(a, b.items) catch {};
    if (res.next_before.len > 0) out.print(a, "\nMore artifacts exist; read the newest {d} or use the API list.", .{n}) catch {};
    return .{ .content = out.items };
}
