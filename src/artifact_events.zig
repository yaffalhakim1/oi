//! Artifact live updates: one stored session event plus one client notice per
//! change. The notice carries metadata only; clients fetch artifact content
//! through the API.

const std = @import("std");
const Allocator = std.mem.Allocator;
const json = @import("json.zig");
const Kernel = @import("Kernel.zig");
const artifacts = @import("artifacts.zig");

pub fn announce(k: *Kernel, a: Allocator, art: *const artifacts.Artifact, action: []const u8, comment_id: []const u8) void {
    emit(k, a, art, action, comment_id, null);
}

pub fn announceReview(k: *Kernel, a: Allocator, art: *const artifacts.Artifact, rv: *const artifacts.Review) void {
    emit(k, a, art, "reviewed", "", rv);
}

fn emit(k: *Kernel, a: Allocator, art: *const artifacts.Artifact, action: []const u8, comment_id: []const u8, rv: ?*const artifacts.Review) void {
    var payload: std.ArrayList(u8) = .empty;
    payload.print(a,
        \\{{"action":{f},"artifact_id":{f},"session_id":{f},"root_session_id":{f},"kind":{f},"title":{f},"version":{d},"status":{f},"summary":{f}
    , .{
        json.fmtString(action),
        json.fmtString(art.id),
        json.fmtString(art.session_id),
        json.fmtString(art.root_session_id),
        json.fmtString(art.kind.name()),
        json.fmtString(art.title),
        art.current_version,
        json.fmtString(art.status.name()),
        json.fmtString(art.version.summary),
    }) catch return;
    if (comment_id.len > 0) {
        payload.print(a, ",\"comment_id\":{f}", .{json.fmtString(comment_id)}) catch return;
    }
    if (rv) |r| {
        payload.print(a, ",\"decision\":{f},\"review_id\":{f}", .{ json.fmtString(r.decision.name()), json.fmtString(r.id) }) catch return;
    }
    payload.appendSlice(a, "}") catch return;
    _ = k.store.append(a, art.session_id, "artifact", payload.items, .{}) catch {};
    const text = std.fmt.allocPrint(a, "artifact {s}: {s} v{d} ({s})", .{ action, art.title, art.current_version, art.status.name() }) catch "artifact updated";
    k.emit(.{
        .kind = .notice,
        .session_id = art.session_id,
        .root_session_id = art.root_session_id,
        .tool_id = art.id,
        .tool_name = "artifact",
        .text = text,
        .raw = payload.items,
    });
}
