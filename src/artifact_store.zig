//! Artifact persistence: SQLite metadata plus content-addressed files under
//! `<data_dir>/artifacts/blobs`. Runs on the main thread for writes and on a
//! read-only connection for reads.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Store = @import("Store.zig");
const sqlite = @import("sqlite.zig");
const util = @import("util.zig");
const artifacts = @import("artifacts.zig");
const blobs = @import("artifact_blobs.zig");
const sessions = @import("artifact_sessions.zig");

pub const Error = error{ Invalid, NotFound, Conflict, TooLarge, Sqlite, Storage, OutOfMemory };

// ---- artifacts ------------------------------------------------------------------

const artifact_select =
    \\SELECT a.id, a.session_id, a.root_session_id, a.kind, a.title, a.status,
    \\  a.current_version, a.created_ns, a.updated_ns,
    \\  v.artifact_id, v.version, v.media_type, v.size, v.summary, v.created_ns, v.created_by,
    \\  (SELECT COUNT(*) FROM artifact_comments c WHERE c.artifact_id = a.id),
    \\  (SELECT COUNT(*) FROM artifact_comments c WHERE c.artifact_id = a.id AND c.submitted_event_id = '')
    \\FROM artifacts a JOIN artifact_versions v ON v.artifact_id = a.id AND v.version = a.current_version
;

fn readArtifact(a: Allocator, st: *sqlite.Stmt) Error!artifacts.Artifact {
    const kind = artifacts.parseKind(st.text(3)) orelse return error.Storage;
    const status = artifacts.parseStatus(st.text(5)) orelse return error.Storage;
    return .{
        .id = try a.dupe(u8, st.text(0)),
        .session_id = try a.dupe(u8, st.text(1)),
        .root_session_id = try a.dupe(u8, st.text(2)),
        .kind = kind,
        .title = try a.dupe(u8, st.text(4)),
        .status = status,
        .current_version = st.int(6),
        .created_ns = st.int(7),
        .updated_ns = st.int(8),
        .version = .{
            .artifact_id = try a.dupe(u8, st.text(9)),
            .version = st.int(10),
            .media_type = try a.dupe(u8, st.text(11)),
            .size = st.int(12),
            .summary = try a.dupe(u8, st.text(13)),
            .created_ns = st.int(14),
            .created_by = try a.dupe(u8, st.text(15)),
        },
        .comments = st.int(16),
        .unsubmitted_comments = st.int(17),
    };
}

pub fn get(db: sqlite.Db, a: Allocator, id: []const u8) Error!artifacts.Artifact {
    if (id.len == 0) return error.NotFound;
    var st = try db.prepare(artifact_select ++ " WHERE a.id = ?", .{id});
    defer st.deinit();
    if (!try st.step()) return error.NotFound;
    return readArtifact(a, &st);
}

pub const CreateInput = struct {
    session_id: []const u8,
    kind: artifacts.Kind,
    title: []const u8,
    media_type: []const u8,
    data: []const u8,
    summary: []const u8 = "",
    review: bool,
    created_by: []const u8 = "",
};

pub fn create(db: sqlite.Db, io: Io, a: Allocator, data_dir: []const u8, in: CreateInput) Error!artifacts.Artifact {
    if (artifacts.titleError(in.title)) |_| return error.Invalid;
    if (artifacts.summaryError(in.summary)) |_| return error.Invalid;
    if (in.data.len > artifacts.maxSize(in.kind)) return error.TooLarge;
    if (artifacts.contentError(in.kind, in.data)) |_| return error.Invalid;
    const mt = artifacts.resolveMediaType(in.kind, in.media_type) orelse return error.Invalid;
    const root = try sessions.root(db, a, in.session_id);
    const hash = try blobs.writeBlob(a, io, data_dir, in.data);
    const id = try util.newId(a, io, "art_");
    const now = util.nowNs(io);
    const status: artifacts.Status = if (in.review) .pending_review else .draft;
    const by = if (in.created_by.len > 0) in.created_by else in.session_id;
    try db.exec("BEGIN IMMEDIATE");
    errdefer db.exec("ROLLBACK") catch {};
    try db.run("INSERT INTO artifacts(id, session_id, root_session_id, kind, title, status, current_version, created_ns, updated_ns) VALUES (?, ?, ?, ?, ?, ?, 1, ?, ?)", .{
        id, in.session_id, root, in.kind.name(), in.title, status.name(), now, now,
    });
    try db.run("INSERT INTO artifact_versions(artifact_id, version, content_hash, media_type, size, summary, created_ns, created_by) VALUES (?, 1, ?, ?, ?, ?, ?, ?)", .{
        id, @as([]const u8, &hash), mt, @as(i64, @intCast(in.data.len)), in.summary, now, by,
    });
    try db.exec("COMMIT");
    return get(db, a, id);
}

pub const UpdateInput = struct {
    artifact_id: []const u8,
    data: []const u8,
    media_type: []const u8 = "",
    summary: []const u8 = "",
    review: bool = false,
    if_version: i64 = 0,
    created_by: []const u8 = "",
};

pub fn addVersion(db: sqlite.Db, io: Io, a: Allocator, data_dir: []const u8, in: UpdateInput) Error!artifacts.Artifact {
    const art = try get(db, a, in.artifact_id);
    if (artifacts.summaryError(in.summary)) |_| return error.Invalid;
    if (in.data.len > artifacts.maxSize(art.kind)) return error.TooLarge;
    if (artifacts.contentError(art.kind, in.data)) |_| return error.Invalid;
    const mt = if (in.media_type.len > 0)
        artifacts.resolveMediaType(art.kind, in.media_type) orelse return error.Invalid
    else
        artifacts.resolveMediaType(art.kind, art.version.media_type) orelse return error.Invalid;
    if (in.if_version != 0 and in.if_version != art.current_version) return error.Conflict;
    const hash = try blobs.writeBlob(a, io, data_dir, in.data);
    const now = util.nowNs(io);
    const status: artifacts.Status = if (in.review) .pending_review else .draft;
    const by = if (in.created_by.len > 0) in.created_by else "user";
    try db.exec("BEGIN IMMEDIATE");
    errdefer db.exec("ROLLBACK") catch {};
    var cur_st = try db.prepare("SELECT current_version FROM artifacts WHERE id = ?", .{in.artifact_id});
    defer cur_st.deinit();
    if (!try cur_st.step()) return error.NotFound;
    const cur = cur_st.int(0);
    if (in.if_version != 0 and in.if_version != cur) return error.Conflict;
    const next = cur + 1;
    if (cur >= artifacts.max_version) return error.TooLarge;
    try db.run("INSERT INTO artifact_versions(artifact_id, version, content_hash, media_type, size, summary, created_ns, created_by) VALUES (?, ?, ?, ?, ?, ?, ?, ?)", .{
        in.artifact_id, next, @as([]const u8, &hash), mt, @as(i64, @intCast(in.data.len)), in.summary, now, by,
    });
    try db.run("UPDATE artifacts SET current_version = ?, status = ?, updated_ns = ? WHERE id = ?", .{ next, status.name(), now, in.artifact_id });
    try db.exec("COMMIT");
    return get(db, a, in.artifact_id);
}

pub const ListOptions = struct {
    session: []const u8 = "",
    status: []const u8 = "",
    kind: []const u8 = "",
    before: []const u8 = "",
    limit: usize = 50,
};

pub const ListResult = struct {
    items: []artifacts.Artifact,
    next_before: []const u8 = "",
};

pub fn list(db: sqlite.Db, a: Allocator, opts: ListOptions) Error!ListResult {
    const root = if (opts.session.len > 0) try sessions.root(db, a, opts.session) else "";
    var cns: i64 = 0;
    var cid: []const u8 = "";
    const has_cursor: i64 = if (opts.before.len > 0) 1 else 0;
    if (opts.before.len > 0) {
        var cst = try db.prepare("SELECT updated_ns, id FROM artifacts WHERE id = ?", .{opts.before});
        defer cst.deinit();
        if (!try cst.step()) return error.Invalid;
        cns = cst.int(0);
        cid = try a.dupe(u8, cst.text(1));
    }
    const want = @min(opts.limit, 200) + 1;
    var st = try db.prepare(
        artifact_select ++
            \\ WHERE (? = '' OR a.root_session_id = ?)
            \\   AND (? = '' OR a.status = ?)
            \\   AND (? = '' OR a.kind = ?)
            \\   AND (? = 0 OR a.updated_ns < ? OR (a.updated_ns = ? AND a.id < ?))
            \\ ORDER BY a.updated_ns DESC, a.id DESC LIMIT ?
        , .{ root, root, opts.status, opts.status, opts.kind, opts.kind, has_cursor, cns, cns, cid, @as(i64, @intCast(want)) });
    defer st.deinit();
    var out: std.ArrayList(artifacts.Artifact) = .empty;
    while (try st.step()) try out.append(a, try readArtifact(a, &st));
    const more = out.items.len > @min(opts.limit, 200);
    if (more) _ = out.pop();
    const next: []const u8 = if (more and out.items.len > 0) try a.dupe(u8, out.items[out.items.len - 1].id) else "";
    return .{ .items = try out.toOwnedSlice(a), .next_before = next };
}

// ---- versions -------------------------------------------------------------------

const version_select =
    \\SELECT artifact_id, version, media_type, size, summary, created_ns, created_by
    \\FROM artifact_versions
;

fn readVersion(a: Allocator, st: *sqlite.Stmt) Allocator.Error!artifacts.Version {
    return .{
        .artifact_id = try a.dupe(u8, st.text(0)),
        .version = st.int(1),
        .media_type = try a.dupe(u8, st.text(2)),
        .size = st.int(3),
        .summary = try a.dupe(u8, st.text(4)),
        .created_ns = st.int(5),
        .created_by = try a.dupe(u8, st.text(6)),
    };
}

pub fn getVersion(db: sqlite.Db, a: Allocator, artifact_id: []const u8, version: i64) Error!artifacts.Version {
    if (version <= 0) return error.NotFound;
    var st = try db.prepare(version_select ++ " WHERE artifact_id = ? AND version = ?", .{ artifact_id, version });
    defer st.deinit();
    if (!try st.step()) return error.NotFound;
    return readVersion(a, &st);
}

pub const VersionList = struct {
    items: []artifacts.Version,
    next_before: i64 = 0,
};

pub fn listVersions(db: sqlite.Db, a: Allocator, artifact_id: []const u8, before: i64, limit: usize) Error!VersionList {
    var ex = try db.prepare("SELECT 1 FROM artifacts WHERE id = ?", .{artifact_id});
    defer ex.deinit();
    if (!try ex.step()) return error.NotFound;
    const want = @min(limit, 200) + 1;
    var st = try db.prepare(version_select ++ " WHERE artifact_id = ? AND (? = 0 OR version < ?) ORDER BY version DESC LIMIT ?", .{ artifact_id, before, before, @as(i64, @intCast(want)) });
    defer st.deinit();
    var out: std.ArrayList(artifacts.Version) = .empty;
    while (try st.step()) try out.append(a, try readVersion(a, &st));
    const more = out.items.len > @min(limit, 200);
    if (more) _ = out.pop();
    const next: i64 = if (more and out.items.len > 0) out.items[out.items.len - 1].version else 0;
    return .{ .items = try out.toOwnedSlice(a), .next_before = next };
}

/// Reads the bytes of one version (and its metadata) for line checks or the
/// content endpoint.
pub fn versionContent(db: sqlite.Db, io: Io, a: Allocator, data_dir: []const u8, artifact_id: []const u8, version: i64) Error!struct { version: artifacts.Version, data: []u8 } {
    const v = try getVersion(db, a, artifact_id, version);
    var kst = try db.prepare("SELECT kind FROM artifacts WHERE id = ?", .{artifact_id});
    defer kst.deinit();
    if (!try kst.step()) return error.NotFound;
    const kind = artifacts.parseKind(kst.text(0)) orelse return error.Storage;
    var hst = try db.prepare("SELECT content_hash FROM artifact_versions WHERE artifact_id = ? AND version = ?", .{ artifact_id, version });
    defer hst.deinit();
    if (!try hst.step()) return error.NotFound;
    const hash = try a.dupe(u8, hst.text(0));
    const data = try blobs.readBlob(a, io, data_dir, hash, artifacts.maxSize(kind));
    return .{ .version = v, .data = data };
}

// ---- comments -------------------------------------------------------------------

const comment_select =
    \\SELECT id, artifact_id, version, line_start, line_end, quote, body, author, created_ns, submitted_event_id
    \\FROM artifact_comments
;

fn readComment(a: Allocator, st: *sqlite.Stmt) Allocator.Error!artifacts.Comment {
    return .{
        .id = try a.dupe(u8, st.text(0)),
        .artifact_id = try a.dupe(u8, st.text(1)),
        .version = st.int(2),
        .line_start = st.int(3),
        .line_end = st.int(4),
        .quote = try a.dupe(u8, st.text(5)),
        .body = try a.dupe(u8, st.text(6)),
        .author = try a.dupe(u8, st.text(7)),
        .created_ns = st.int(8),
        .submitted = st.text(9).len > 0,
    };
}

pub const CommentInput = struct {
    artifact_id: []const u8,
    version: i64 = 0,
    line_start: i64 = 0,
    line_end: i64 = 0,
    quote: []const u8 = "",
    body: []const u8,
    author: []const u8 = "user",
};

pub fn addComment(db: sqlite.Db, io: Io, a: Allocator, data_dir: []const u8, in: CommentInput) Error!artifacts.Comment {
    const art = try get(db, a, in.artifact_id);
    if (artifacts.commentBodyError(in.body)) |_| return error.Invalid;
    if (artifacts.quoteError(in.quote)) |_| return error.Invalid;
    const version = if (in.version > 0) in.version else art.current_version;
    const vc = versionContent(db, io, a, data_dir, art.id, version) catch |e| switch (e) {
        error.NotFound => return error.NotFound,
        else => return e,
    };
    if (artifacts.lineRangeError(art.kind, vc.data, in.line_start, in.line_end)) |_| return error.Invalid;
    const end = if (in.line_start == 0) 0 else if (in.line_end == 0) in.line_start else in.line_end;
    const id = try util.newId(a, io, "cmt_");
    const now = util.nowNs(io);
    try db.run("INSERT INTO artifact_comments(id, artifact_id, version, line_start, line_end, quote, body, author, created_ns, submitted_event_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, '')", .{
        id, art.id, version, in.line_start, end, in.quote, in.body, in.author, now,
    });
    return .{
        .id = id, .artifact_id = art.id, .version = version, .line_start = in.line_start, .line_end = end,
        .quote = try a.dupe(u8, in.quote), .body = try a.dupe(u8, in.body), .author = try a.dupe(u8, in.author),
        .created_ns = now, .submitted = false,
    };
}

pub const CommentList = struct {
    items: []artifacts.Comment,
    next_after: []const u8 = "",
};

pub fn listComments(db: sqlite.Db, a: Allocator, artifact_id: []const u8, version: i64, after: []const u8, limit: usize) Error!CommentList {
    _ = try get(db, a, artifact_id);
    var cns: i64 = 0;
    var cid: []const u8 = "";
    const has_cursor: i64 = if (after.len > 0) 1 else 0;
    if (after.len > 0) {
        var cst = try db.prepare("SELECT created_ns, id FROM artifact_comments WHERE id = ? AND artifact_id = ?", .{ after, artifact_id });
        defer cst.deinit();
        if (!try cst.step()) return error.Invalid;
        cns = cst.int(0);
        cid = try a.dupe(u8, cst.text(1));
    }
    const want = @min(limit, 500) + 1;
    var st = try db.prepare(
        comment_select ++
            \\ WHERE artifact_id = ? AND (? = 0 OR version = ?)
            \\   AND (? = 0 OR created_ns > ? OR (created_ns = ? AND id > ?))
            \\ ORDER BY created_ns ASC, id ASC LIMIT ?
        , .{ artifact_id, version, version, has_cursor, cns, cns, cid, @as(i64, @intCast(want)) });
    defer st.deinit();
    var out: std.ArrayList(artifacts.Comment) = .empty;
    while (try st.step()) try out.append(a, try readComment(a, &st));
    const more = out.items.len > @min(limit, 500);
    if (more) _ = out.pop();
    const next: []const u8 = if (more and out.items.len > 0) try a.dupe(u8, out.items[out.items.len - 1].id) else "";
    return .{ .items = try out.toOwnedSlice(a), .next_after = next };
}

/// Unsubmitted comments of one version, in line order: the feedback a
/// review resume prompt carries.
pub fn unsubmittedComments(db: sqlite.Db, a: Allocator, artifact_id: []const u8, version: i64) Error![]artifacts.Comment {
    var st = try db.prepare(comment_select ++ " WHERE artifact_id = ? AND version = ? AND submitted_event_id = '' ORDER BY line_start ASC, created_ns ASC, id ASC", .{ artifact_id, version });
    defer st.deinit();
    var out: std.ArrayList(artifacts.Comment) = .empty;
    while (try st.step()) try out.append(a, try readComment(a, &st));
    return out.toOwnedSlice(a);
}

pub fn deleteComment(db: sqlite.Db, artifact_id: []const u8, comment_id: []const u8) Error!void {
    var st = try db.prepare("SELECT submitted_event_id FROM artifact_comments WHERE id = ? AND artifact_id = ?", .{ comment_id, artifact_id });
    defer st.deinit();
    if (!try st.step()) return error.NotFound;
    if (st.text(0).len > 0) return error.Conflict;
    try db.run("DELETE FROM artifact_comments WHERE id = ? AND artifact_id = ?", .{ comment_id, artifact_id });
}

/// Marks unsubmitted comments as delivered. `version` 0 marks every version.
pub fn markCommentsSubmitted(db: sqlite.Db, artifact_id: []const u8, version: i64, event_ref: []const u8) Error!void {
    if (event_ref.len == 0) return;
    try db.run("UPDATE artifact_comments SET submitted_event_id = ? WHERE artifact_id = ? AND (? = 0 OR version = ?) AND submitted_event_id = ''", .{ event_ref, artifact_id, version, version });
}

pub fn markCommentSubmittedById(db: sqlite.Db, comment_id: []const u8, event_ref: []const u8) Error!void {
    if (event_ref.len == 0 or comment_id.len == 0) return;
    try db.run("UPDATE artifact_comments SET submitted_event_id = ? WHERE id = ? AND submitted_event_id = ''", .{ event_ref, comment_id });
}

// ---- reviews --------------------------------------------------------------------

pub const ReviewInput = struct {
    artifact_id: []const u8,
    version: i64,
    decision: artifacts.Decision,
    note: []const u8 = "",
    author: []const u8 = "user",
};

pub fn addReview(db: sqlite.Db, io: Io, a: Allocator, in: ReviewInput) Error!artifacts.Review {
    if (artifacts.noteError(in.note)) |_| return error.Invalid;
    try db.exec("BEGIN IMMEDIATE");
    errdefer db.exec("ROLLBACK") catch {};
    var ast = try db.prepare("SELECT current_version, status FROM artifacts WHERE id = ?", .{in.artifact_id});
    defer ast.deinit();
    if (!try ast.step()) return error.NotFound;
    const current = ast.int(0);
    const status = ast.text(1);
    if (!std.mem.eql(u8, status, "pending_review") or in.version != current) return error.Conflict;
    const id = try util.newId(a, io, "rev_");
    const now = util.nowNs(io);
    const new_status: artifacts.Status = if (in.decision == .approve) .approved else .rejected;
    try db.run("INSERT INTO artifact_reviews(id, artifact_id, version, decision, note, author, created_ns, prompt_event_id) VALUES (?, ?, ?, ?, ?, ?, ?, '')", .{
        id, in.artifact_id, in.version, in.decision.name(), in.note, in.author, now,
    });
    try db.run("UPDATE artifacts SET status = ?, updated_ns = ? WHERE id = ?", .{ new_status.name(), now, in.artifact_id });
    try db.exec("COMMIT");
    return .{
        .id = id, .artifact_id = try a.dupe(u8, in.artifact_id), .version = in.version, .decision = in.decision,
        .note = try a.dupe(u8, in.note), .author = try a.dupe(u8, in.author), .created_ns = now, .prompt_event_id = "",
    };
}

pub fn setReviewPrompt(db: sqlite.Db, review_id: []const u8, event_ref: []const u8) Error!void {
    if (event_ref.len == 0) return;
    try db.run("UPDATE artifact_reviews SET prompt_event_id = ? WHERE id = ?", .{ event_ref, review_id });
}

test {
    _ = @import("artifact_store_tests.zig");
}
