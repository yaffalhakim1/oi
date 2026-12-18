const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Store = @import("Store.zig");
const store = @import("artifact_store.zig");
const blobs = @import("artifact_blobs.zig");
const artifacts = @import("artifacts.zig");
const create = store.create;
const addVersion = store.addVersion;
const get = store.get;
const list = store.list;
const addComment = store.addComment;
const listComments = store.listComments;
const unsubmittedComments = store.unsubmittedComments;
const deleteComment = store.deleteComment;
const markCommentsSubmitted = store.markCommentsSubmitted;
const addReview = store.addReview;
const setReviewPrompt = store.setReviewPrompt;

fn testStore(a: Allocator, io: Io) !Store {
    var msg: [256]u8 = @splat(0);
    var s = try Store.open(io, ":memory:", &msg);
    _ = try s.createSession(a, "/w", .{});
    return s;
}

test "blob write and read round trip, hash path only" {
    var threaded: Io.Threaded = .init(testing.allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", a);
    const h = try blobs.writeBlob(a, io, dir, "hello artifact");
    const data = try blobs.readBlob(a, io, dir, &h, artifacts.maxSize(.image));
    try testing.expectEqualStrings("hello artifact", data);
    try testing.expectError(error.NotFound, blobs.readBlob(a, io, dir, "0000000000000000000000000000000000000000000000000000000000000000", artifacts.maxSize(.image)));
    try testing.expectError(error.Storage, blobs.readBlob(a, io, dir, "../../secret", artifacts.maxSize(.image)));
}

test "create, version conflict, comments and review transitions" {
    var threaded: Io.Threaded = .init(testing.allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_dir = try tmp.dir.realPathFileAlloc(io, ".", a);
    var s = try testStore(a, io);
    defer s.close();
    const sid = "s_test";
    _ = try s.createSession(a, "/w", .{ .id = sid });

    const art = try create(s.db, io, a, data_dir, .{ .session_id = sid, .kind = .plan, .title = "Plan", .media_type = "text/markdown", .data = "line one\nline two\n", .review = true });
    try testing.expectEqualStrings("pending_review", art.status.name());
    try testing.expectEqual(@as(i64, 1), art.current_version);

    try testing.expectError(error.Conflict, addVersion(s.db, io, a, data_dir, .{ .artifact_id = art.id, .data = "v2", .if_version = 99 }));
    const v2 = try addVersion(s.db, io, a, data_dir, .{ .artifact_id = art.id, .data = "line one\nline two\nline three\n", .if_version = 1, .summary = "v2", .review = true });
    try testing.expectEqual(@as(i64, 2), v2.current_version);
    try testing.expectEqualStrings("v2", v2.version.summary);

    const c = try addComment(s.db, io, a, data_dir, .{ .artifact_id = art.id, .version = 2, .line_start = 2, .line_end = 3, .body = "change this" });
    try testing.expect(!c.submitted);
    try testing.expectError(error.Invalid, addComment(s.db, io, a, data_dir, .{ .artifact_id = art.id, .version = 2, .line_start = 99, .body = "outside" }));
    const unsub = try unsubmittedComments(s.db, a, art.id, 2);
    try testing.expectEqual(@as(usize, 1), unsub.len);
    try testing.expectEqualStrings("change this", unsub[0].body);

    const rv = try addReview(s.db, io, a, .{ .artifact_id = art.id, .version = 2, .decision = .approve });
    const after = try get(s.db, a, art.id);
    try testing.expectEqualStrings("approved", after.status.name());
    try testing.expectError(error.Conflict, addReview(s.db, io, a, .{ .artifact_id = art.id, .version = 2, .decision = .reject }));
    try markCommentsSubmitted(s.db, art.id, 2, rv.id);
    try setReviewPrompt(s.db, rv.id, rv.id);
    const listed = try listComments(s.db, a, art.id, 2, "", 10);
    try testing.expect(listed.items[0].submitted);
    try testing.expectError(error.Conflict, deleteComment(s.db, art.id, c.id));

    const one = try list(s.db, a, .{ .session = sid });
    try testing.expectEqual(@as(usize, 1), one.items.len);
    try testing.expectEqualStrings(art.id, one.items[0].id);
    const other = try s.createSession(a, "/w", .{ .id = "s_other" });
    _ = other;
    const none = try list(s.db, a, .{ .session = "s_other" });
    try testing.expectEqual(@as(usize, 0), none.items.len);
}
