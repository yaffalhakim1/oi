//! Artifact HTTP handlers and JSON shapes. Reads run on a read-only store
//! connection; mutations run on the main thread through serve.zig's command
//! queue. Pure formatting and validation live here so serve.zig stays small.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const json = @import("json.zig");
const util = @import("util.zig");
const media = @import("media.zig");
const Kernel = @import("Kernel.zig");
const sqlite = @import("sqlite.zig");
const artifacts = @import("artifacts.zig");
const store = @import("artifact_store.zig");
const events = @import("artifact_events.zig");
const format = @import("artifact_format.zig");

pub const max_body = 16 * 1024 * 1024;

pub const Reply = struct {
    status: u16,
    body: []const u8,
};

pub fn badRequest(a: Allocator, message: []const u8) Reply {
    return errorReply(a, 400, "bad_request", message);
}

pub fn errorReply(a: Allocator, status: u16, code: []const u8, message: []const u8) Reply {
    return .{ .status = status, .body = std.fmt.allocPrint(a, "{{\"error\":{{\"code\":{f},\"message\":{f}}}}}", .{ json.fmtString(code), json.fmtString(message) }) catch "{\"error\":{\"code\":\"internal\",\"message\":\"out of memory\"}}" };
}

pub fn storeReply(a: Allocator, e: store.Error) Reply {
    return switch (e) {
        error.Invalid => errorReply(a, 400, "bad_request", "invalid artifact input"),
        error.NotFound => errorReply(a, 404, "not_found", "artifact or session not found"),
        error.Conflict => errorReply(a, 409, "conflict", "artifact version or review conflict"),
        error.TooLarge => errorReply(a, 413, "too_large", "artifact content is too large"),
        error.OutOfMemory => errorReply(a, 500, "internal", "out of memory"),
        else => errorReply(a, 500, "internal", "artifact storage error"),
    };
}

fn writeArtifact(a: Allocator, b: *std.ArrayList(u8), art: artifacts.Artifact) Allocator.Error!void {
    try b.print(a, "{{\"id\":{f},\"session_id\":{f},\"root_session_id\":{f},\"kind\":{f},\"title\":{f},\"status\":{f},\"current_version\":{d},\"created_ns\":{d},\"updated_ns\":{d},\"version\":", .{
        json.fmtString(art.id), json.fmtString(art.session_id), json.fmtString(art.root_session_id),
        json.fmtString(art.kind.name()), json.fmtString(art.title), json.fmtString(art.status.name()),
        art.current_version, art.created_ns, art.updated_ns,
    });
    try writeVersion(a, b, art.version);
    try b.print(a, ",\"comments\":{d},\"unsubmitted_comments\":{d}}}", .{ art.comments, art.unsubmitted_comments });
}

fn writeVersion(a: Allocator, b: *std.ArrayList(u8), v: artifacts.Version) Allocator.Error!void {
    try b.print(a, "{{\"artifact_id\":{f},\"version\":{d},\"media_type\":{f},\"size\":{d},\"summary\":{f},\"created_ns\":{d},\"created_by\":{f}}}", .{
        json.fmtString(v.artifact_id), v.version, json.fmtString(v.media_type), v.size, json.fmtString(v.summary), v.created_ns, json.fmtString(v.created_by),
    });
}

fn writeComment(a: Allocator, b: *std.ArrayList(u8), c: artifacts.Comment) Allocator.Error!void {
    try b.print(a, "{{\"id\":{f},\"artifact_id\":{f},\"version\":{d},\"line_start\":{d},\"line_end\":{d},\"quote\":{f},\"body\":{f},\"author\":{f},\"created_ns\":{d},\"submitted\":{}}}", .{
        json.fmtString(c.id), json.fmtString(c.artifact_id), c.version, c.line_start, c.line_end,
        json.fmtString(c.quote), json.fmtString(c.body), json.fmtString(c.author), c.created_ns, c.submitted,
    });
}

pub fn reviewJson(a: Allocator, r: artifacts.Review) Allocator.Error![]const u8 {
    var b: std.ArrayList(u8) = .empty;
    try b.print(a, "{{\"id\":{f},\"artifact_id\":{f},\"version\":{d},\"decision\":{f},\"note\":{f},\"author\":{f},\"created_ns\":{d},\"prompt_event_id\":{f}}}", .{
        json.fmtString(r.id), json.fmtString(r.artifact_id), r.version, json.fmtString(r.decision.name()),
        json.fmtString(r.note), json.fmtString(r.author), r.created_ns, json.fmtString(r.prompt_event_id),
    });
    return b.toOwnedSlice(a);
}

pub fn artifactJson(a: Allocator, art: artifacts.Artifact) Allocator.Error![]const u8 {
    var b: std.ArrayList(u8) = .empty;
    try writeArtifact(a, &b, art);
    return b.toOwnedSlice(a);
}

fn commentJson(a: Allocator, c: artifacts.Comment) Allocator.Error![]const u8 {
    var b: std.ArrayList(u8) = .empty;
    try writeComment(a, &b, c);
    return b.toOwnedSlice(a);
}

fn versionJson(a: Allocator, v: artifacts.Version) Allocator.Error![]const u8 {
    var b: std.ArrayList(u8) = .empty;
    try writeVersion(a, &b, v);
    return b.toOwnedSlice(a);
}

fn param(query: []const u8, key: []const u8) []const u8 {
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |kv| {
        const eq = std.mem.findScalar(u8, kv, '=') orelse continue;
        if (eq > 0 and std.mem.eql(u8, kv[0..eq], key)) return kv[eq + 1 ..];
    }
    return "";
}

fn intOrZero(s: []const u8) i64 {
    return std.fmt.parseInt(i64, s, 10) catch 0;
}

// ---- reads ----------------------------------------------------------------------

pub fn list(db: sqlite.Db, a: Allocator, query: []const u8) Reply {
    const status_raw = param(query, "status");
    if (status_raw.len > 0 and artifacts.parseStatus(status_raw) == null) return badRequest(a, "unknown status filter");
    const kind_raw = param(query, "kind");
    if (kind_raw.len > 0 and artifacts.parseKind(kind_raw) == null) return badRequest(a, "unknown kind filter");
    const lim_raw = intOrZero(param(query, "limit"));
    const lim: usize = if (lim_raw <= 0) 50 else @intCast(@min(lim_raw, 200));
    const res = store.list(db, a, .{
        .session = param(query, "session"),
        .status = status_raw,
        .kind = kind_raw,
        .before = param(query, "before"),
        .limit = lim,
    }) catch |e| return storeReply(a, e);
    var b: std.ArrayList(u8) = .empty;
    b.appendSlice(a, "{\"artifacts\":[") catch return errorReply(a, 500, "internal", "out of memory");
    for (res.items, 0..) |art, i| {
        if (i > 0) b.append(a, ',') catch return errorReply(a, 500, "internal", "out of memory");
        writeArtifact(a, &b, art) catch return errorReply(a, 500, "internal", "out of memory");
    }
    if (res.next_before.len > 0) {
        b.print(a, "],\"next_before\":{f}}}", .{json.fmtString(res.next_before)}) catch return errorReply(a, 500, "internal", "out of memory");
    } else {
        b.appendSlice(a, "],\"next_before\":null}") catch return errorReply(a, 500, "internal", "out of memory");
    }
    return .{ .status = 200, .body = b.items };
}

pub fn get(db: sqlite.Db, a: Allocator, id: []const u8) Reply {
    const art = store.get(db, a, id) catch |e| return storeReply(a, e);
    return .{ .status = 200, .body = artifactJson(a, art) catch return errorReply(a, 500, "internal", "out of memory") };
}

pub fn versions(db: sqlite.Db, a: Allocator, id: []const u8, query: []const u8) Reply {
    const before = intOrZero(param(query, "before"));
    const lim_raw = intOrZero(param(query, "limit"));
    const lim: usize = if (lim_raw <= 0) 50 else @intCast(std.math.clamp(lim_raw, 1, 200));
    const res = store.listVersions(db, a, id, before, lim) catch |e| return storeReply(a, e);
    var b: std.ArrayList(u8) = .empty;
    b.appendSlice(a, "{\"versions\":[") catch return errorReply(a, 500, "internal", "out of memory");
    for (res.items, 0..) |v, i| {
        if (i > 0) b.append(a, ',') catch return errorReply(a, 500, "internal", "out of memory");
        writeVersion(a, &b, v) catch return errorReply(a, 500, "internal", "out of memory");
    }
    if (res.next_before > 0) {
        b.print(a, "],\"next_before\":{d}}}", .{res.next_before}) catch return errorReply(a, 500, "internal", "out of memory");
    } else b.appendSlice(a, "],\"next_before\":null}") catch return errorReply(a, 500, "internal", "out of memory");
    return .{ .status = 200, .body = b.items };
}

pub fn version(db: sqlite.Db, a: Allocator, id: []const u8, version_raw: []const u8) Reply {
    const vnum = std.fmt.parseInt(i64, version_raw, 10) catch return badRequest(a, "version must be a number");
    const v = store.getVersion(db, a, id, vnum) catch |e| return storeReply(a, e);
    return .{ .status = 200, .body = versionJson(a, v) catch return errorReply(a, 500, "internal", "out of memory") };
}

pub const Content = struct {
    bytes: []u8,
    filename: []const u8,
};

pub const ContentResult = union(enum) {
    ok: Content,
    err: Reply,
};

pub fn content(db: sqlite.Db, io: Io, a: Allocator, data_dir: []const u8, id: []const u8, version_raw: []const u8) ContentResult {
    const vnum = std.fmt.parseInt(i64, version_raw, 10) catch return .{ .err = badRequest(a, "version must be a number") };
    const vc = store.versionContent(db, io, a, data_dir, id, vnum) catch |e| return .{ .err = storeReply(a, e) };
    const filename = std.fmt.allocPrint(a, "{s}-v{d}.{s}", .{ id, vnum, artifacts.extensionFor(vc.version.media_type) }) catch return .{ .err = errorReply(a, 500, "internal", "out of memory") };
    return .{ .ok = .{ .bytes = vc.data, .filename = filename } };
}

pub fn comments(db: sqlite.Db, a: Allocator, id: []const u8, query: []const u8) Reply {
    const version_num = intOrZero(param(query, "version"));
    const lim_raw = intOrZero(param(query, "limit"));
    const lim: usize = if (lim_raw <= 0) 100 else @intCast(std.math.clamp(lim_raw, 1, 500));
    const res = store.listComments(db, a, id, version_num, param(query, "after"), lim) catch |e| return storeReply(a, e);
    var b: std.ArrayList(u8) = .empty;
    b.appendSlice(a, "{\"comments\":[") catch return errorReply(a, 500, "internal", "out of memory");
    for (res.items, 0..) |c, i| {
        if (i > 0) b.append(a, ',') catch return errorReply(a, 500, "internal", "out of memory");
        writeComment(a, &b, c) catch return errorReply(a, 500, "internal", "out of memory");
    }
    if (res.next_after.len > 0) {
        b.print(a, "],\"next_after\":{f}}}", .{json.fmtString(res.next_after)}) catch return errorReply(a, 500, "internal", "out of memory");
    } else b.appendSlice(a, "],\"next_after\":null}") catch return errorReply(a, 500, "internal", "out of memory");
    return .{ .status = 200, .body = b.items };
}

// ---- request parsing (mutations) -------------------------------------------------

fn decodeBody(a: Allocator, v: json.Value, kind: artifacts.Kind, why: *[]const u8) ?[]const u8 {
    if (json.get(v, "content")) |cv| {
        const s = json.asStr(cv) orelse {
            why.* = "content must be a string";
            return null;
        };
        if (s.len > artifacts.maxSize(kind)) {
            why.* = "content is over the size limit for this kind";
            return null;
        }
        return s;
    }
    if (json.get(v, "data")) |dv| {
        const s = json.asStr(dv) orelse {
            why.* = "data must be a base64 string";
            return null;
        };
        return media.decodeBase64(a, s, artifacts.maxSize(kind)) catch |e| {
            why.* = switch (e) {
                error.TooLarge => "data is over the size limit for this kind",
                else => "data is not valid base64",
            };
            return null;
        };
    }
    why.* = "content or data is required";
    return null;
}

pub fn create(k: *Kernel, a: Allocator, sid: []const u8, body: []const u8) Reply {
    const v = json.parseOrNull(a, body) orelse return badRequest(a, "request body must be a JSON object");
    const kind = artifacts.parseKind(json.str(v, "kind")) orelse return badRequest(a, "kind must be plan, walkthrough, diff, diagram, image, html, or text");
    const title = util.trimSpace(json.str(v, "title"));
    if (artifacts.titleError(title)) |why| return badRequest(a, why);
    const summary = json.str(v, "summary");
    if (artifacts.summaryError(summary)) |why| return badRequest(a, why);
    var why: []const u8 = "";
    const data = decodeBody(a, v, kind, &why) orelse return badRequest(a, why);
    const mt = artifacts.resolveMediaType(kind, json.str(v, "media_type")) orelse return badRequest(a, "media_type does not match the artifact kind");
    const art = store.create(k.store.db, k.io, a, k.cfg.data_dir, .{
        .session_id = sid,
        .kind = kind,
        .title = title,
        .media_type = mt,
        .data = data,
        .summary = summary,
        .review = json.boolOr(v, "review", artifacts.defaultReview(kind)),
        .created_by = "user",
    }) catch |e| return storeReply(a, e);
    events.announce(k, a, &art, "created", "");
    return .{ .status = 201, .body = artifactJson(a, art) catch return errorReply(a, 500, "internal", "out of memory") };
}

pub fn update(k: *Kernel, a: Allocator, id: []const u8, body: []const u8) Reply {
    const v = json.parseOrNull(a, body) orelse return badRequest(a, "request body must be a JSON object");
    const art = store.get(k.store.db, a, id) catch |e| return storeReply(a, e);
    const summary = json.str(v, "summary");
    if (artifacts.summaryError(summary)) |why| return badRequest(a, why);
    var why: []const u8 = "";
    const data = decodeBody(a, v, art.kind, &why) orelse return badRequest(a, why);
    const mt = json.str(v, "media_type");
    const review = json.boolOr(v, "review", artifacts.defaultReview(art.kind));
    const updated = store.addVersion(k.store.db, k.io, a, k.cfg.data_dir, .{
        .artifact_id = art.id,
        .data = data,
        .media_type = mt,
        .summary = summary,
        .review = review,
        .if_version = json.intOr(v, "if_version", 0),
        .created_by = "user",
    }) catch |e| return storeReply(a, e);
    events.announce(k, a, &updated, "updated", "");
    return .{ .status = 201, .body = artifactJson(a, updated) catch return errorReply(a, 500, "internal", "out of memory") };
}

pub fn addComment(k: *Kernel, a: Allocator, id: []const u8, body: []const u8) Reply {
    const v = json.parseOrNull(a, body) orelse return badRequest(a, "request body must be a JSON object");
    const c = store.addComment(k.store.db, k.io, a, k.cfg.data_dir, .{
        .artifact_id = id,
        .version = json.intOr(v, "version", 0),
        .line_start = json.intOr(v, "line_start", 0),
        .line_end = json.intOr(v, "line_end", 0),
        .quote = json.str(v, "quote"),
        .body = json.str(v, "body"),
        .author = "user",
    }) catch |e| return storeReply(a, e);
    const art = store.get(k.store.db, a, id) catch |e| return storeReply(a, e);
    events.announce(k, a, &art, "commented", c.id);
    return .{ .status = 201, .body = commentJson(a, c) catch return errorReply(a, 500, "internal", "out of memory") };
}

pub fn deleteComment(k: *Kernel, a: Allocator, id: []const u8, comment_id: []const u8) Reply {
    store.deleteComment(k.store.db, id, comment_id) catch |e| return storeReply(a, e);
    const art = store.get(k.store.db, a, id) catch |e| return storeReply(a, e);
    events.announce(k, a, &art, "comment_deleted", comment_id);
    return .{ .status = 200, .body = "{\"ok\":true}" };
}

pub const ReviewRequest = struct {
    version: i64,
    decision: artifacts.Decision,
    note: []const u8,
    resume_after: bool,
    delivery: []const u8,
};

pub fn parseReview(a: Allocator, body: []const u8, why: *[]const u8) ?ReviewRequest {
    const v = json.parseOrNull(a, body) orelse {
        why.* = "request body must be a JSON object";
        return null;
    };
    const ver = json.intOr(v, "version", 0);
    if (ver <= 0) {
        why.* = "version is required";
        return null;
    }
    const decision = artifacts.parseDecision(json.str(v, "decision")) orelse {
        why.* = "decision must be approve or reject";
        return null;
    };
    const note = json.str(v, "note");
    if (artifacts.noteError(note)) |e| {
        why.* = e;
        return null;
    }
    const dv = json.str(v, "delivery");
    if (dv.len > 0 and !std.mem.eql(u8, dv, "queue") and !std.mem.eql(u8, dv, "steer")) {
        why.* = "delivery must be queue or steer";
        return null;
    }
    return .{ .version = ver, .decision = decision, .note = note, .resume_after = json.boolOr(v, "resume", true), .delivery = if (dv.len > 0) dv else "queue" };
}

/// Builds the resume prompt text from the decision and open comments.
pub fn resumePrompt(a: Allocator, art: artifacts.Artifact, rv: artifacts.Review, note: []const u8, items: []const artifacts.Comment) ![]const u8 {
    var b: std.ArrayList(u8) = .empty;
    if (rv.decision == .approve) {
        try b.print(a, "Approved artifact {s} ({s}) v{d} \"{s}\". Continue with the plan or work.", .{ art.id, art.kind.name(), rv.version, art.title });
    } else {
        try b.print(a, "Changes requested for artifact {s} ({s}) v{d} \"{s}\". Revise the artifact and request review again before making changes.", .{ art.id, art.kind.name(), rv.version, art.title });
    }
    const trimmed = std.mem.trim(u8, note, " \t\r\n");
    if (trimmed.len > 0) try b.print(a, "\n\nReview note: {s}", .{trimmed});
    if (items.len > 0) {
        try b.appendSlice(a, "\n\nComments:");
        for (items) |c| {
            try b.appendSlice(a, "\n- ");
            try format.writeComment(a, &b, c, false);
        }
    }
    return b.toOwnedSlice(a);
}
