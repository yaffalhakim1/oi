//! Artifact read models: open feedback, full comment and review history.
//! Kept apart from writes so the store module stays small.

const std = @import("std");
const Allocator = std.mem.Allocator;
const sqlite = @import("sqlite.zig");
const artifacts = @import("artifacts.zig");
const store = @import("artifact_store.zig");

pub const Feedback = struct {
    artifact: artifacts.Artifact,
    comments: []artifacts.Comment,
    review: ?artifacts.Review,
};

const comment_select =
    \\SELECT id, artifact_id, version, line_start, line_end, quote, body, author, created_ns, submitted_event_id
    \\FROM artifact_comments
;

const review_select =
    \\SELECT id, artifact_id, version, decision, note, author, created_ns, prompt_event_id
    \\FROM artifact_reviews
;

const version_select =
    \\SELECT artifact_id, version, media_type, size, summary, created_ns, created_by
    \\FROM artifact_versions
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

fn readReview(a: Allocator, st: *sqlite.Stmt) store.Error!artifacts.Review {
    const decision = artifacts.parseDecision(st.text(3)) orelse return error.Storage;
    return .{
        .id = try a.dupe(u8, st.text(0)),
        .artifact_id = try a.dupe(u8, st.text(1)),
        .version = st.int(2),
        .decision = decision,
        .note = try a.dupe(u8, st.text(4)),
        .author = try a.dupe(u8, st.text(5)),
        .created_ns = st.int(6),
        .prompt_event_id = try a.dupe(u8, st.text(7)),
    };
}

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

fn commentsWhere(db: sqlite.Db, a: Allocator, sql: []const u8, args: anytype) store.Error![]artifacts.Comment {
    var st = try db.prepare(sql, args);
    defer st.deinit();
    var out: std.ArrayList(artifacts.Comment) = .empty;
    while (try st.step()) try out.append(a, try readComment(a, &st));
    return out.toOwnedSlice(a);
}

/// Unsubmitted comments of one artifact, all versions, line order.
pub fn unsubmittedForArtifact(db: sqlite.Db, a: Allocator, artifact_id: []const u8) store.Error![]artifacts.Comment {
    return commentsWhere(db, a, comment_select ++ " WHERE artifact_id = ? AND submitted_event_id = '' ORDER BY version ASC, line_start ASC, created_ns ASC, id ASC", .{artifact_id});
}

/// Every comment of an artifact, all versions, oldest version first.
pub fn allComments(db: sqlite.Db, a: Allocator, artifact_id: []const u8) store.Error![]artifacts.Comment {
    return commentsWhere(db, a, comment_select ++ " WHERE artifact_id = ? ORDER BY version ASC, line_start ASC, created_ns ASC, id ASC", .{artifact_id});
}

/// Every review of an artifact, oldest first.
pub fn listReviews(db: sqlite.Db, a: Allocator, artifact_id: []const u8) store.Error![]artifacts.Review {
    var st = try db.prepare(review_select ++ " WHERE artifact_id = ? ORDER BY created_ns ASC, id ASC", .{artifact_id});
    defer st.deinit();
    var out: std.ArrayList(artifacts.Review) = .empty;
    while (try st.step()) try out.append(a, try readReview(a, &st));
    return out.toOwnedSlice(a);
}

/// The newest review of one version, or of the artifact when version is 0.
pub fn latestReview(db: sqlite.Db, a: Allocator, artifact_id: []const u8, version: i64) store.Error!?artifacts.Review {
    const sql = review_select ++ " WHERE artifact_id = ? AND (? = 0 OR version = ?) ORDER BY created_ns DESC, id DESC LIMIT 1";
    var st = try db.prepare(sql, .{ artifact_id, version, version });
    defer st.deinit();
    if (!try st.step()) return null;
    return try readReview(a, &st);
}

/// Every version of an artifact, newest first.
pub fn allVersions(db: sqlite.Db, a: Allocator, artifact_id: []const u8) store.Error![]artifacts.Version {
    var st = try db.prepare(version_select ++ " WHERE artifact_id = ? ORDER BY version DESC", .{artifact_id});
    defer st.deinit();
    var out: std.ArrayList(artifacts.Version) = .empty;
    while (try st.step()) try out.append(a, try readVersion(a, &st));
    return out.toOwnedSlice(a);
}

/// Artifacts that need agent attention on a normal session turn: ones with
/// unsubmitted comments, a pending review, or a review whose prompt was never
/// delivered. Each comes with its unsubmitted comments and latest review.
pub fn openFeedback(db: sqlite.Db, a: Allocator, root_sid: []const u8) store.Error![]Feedback {
    var st = try db.prepare(
        \\SELECT DISTINCT a.id FROM artifacts a
        \\WHERE a.root_session_id = ?
        \\  AND (a.status = 'pending_review'
        \\       OR EXISTS (SELECT 1 FROM artifact_comments c WHERE c.artifact_id = a.id AND c.submitted_event_id = '')
        \\       OR EXISTS (SELECT 1 FROM artifact_reviews r WHERE r.artifact_id = a.id AND r.version = a.current_version AND r.prompt_event_id = ''))
        \\ORDER BY a.updated_ns DESC, a.id DESC
    , .{root_sid});
    defer st.deinit();
    var ids: std.ArrayList([]const u8) = .empty;
    while (try st.step()) try ids.append(a, try a.dupe(u8, st.text(0)));
    var out: std.ArrayList(Feedback) = .empty;
    for (ids.items) |id| {
        const art = store.get(db, a, id) catch |e| switch (e) {
            error.NotFound => continue,
            else => return e,
        };
        const comments = try unsubmittedForArtifact(db, a, id);
        const rv = try latestReview(db, a, id, art.current_version);
        try out.append(a, .{ .artifact = art, .comments = comments, .review = rv });
    }
    return out.toOwnedSlice(a);
}

test {
    _ = @import("artifact_feedback_tests.zig");
}
