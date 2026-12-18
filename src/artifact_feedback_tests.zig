const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Store = @import("Store.zig");
const store = @import("artifact_store.zig");
const feedback = @import("artifact_feedback.zig");
const artifacts = @import("artifacts.zig");
const format = @import("artifact_format.zig");
const json = @import("json.zig");

test "open feedback returns open comments and marks them delivered" {
    var threaded: Io.Threaded = .init(testing.allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_dir = try tmp.dir.realPathFileAlloc(io, ".", a);
    var msg: [256]u8 = @splat(0);
    var s = try Store.open(io, ":memory:", &msg);
    defer s.close();
    const sid = "s_fb";
    _ = try s.createSession(a, "/w", .{ .id = sid });
    const art = try store.create(s.db, io, a, data_dir, .{ .session_id = sid, .kind = .plan, .title = "Plan", .media_type = "text/markdown", .data = "a\nb\n", .review = true });
    _ = try store.addComment(s.db, io, a, data_dir, .{ .artifact_id = art.id, .version = 1, .line_start = 2, .body = "fix line" });
    const before = try feedback.openFeedback(s.db, a, sid);
    try testing.expectEqual(@as(usize, 1), before.len);
    try testing.expectEqual(@as(usize, 1), before[0].comments.len);
    try store.markCommentsSubmitted(s.db, art.id, 0, "e_user");
    const after = try feedback.openFeedback(s.db, a, sid);
    try testing.expectEqual(@as(usize, 1), after.len);
    try testing.expectEqual(@as(usize, 0), after[0].comments.len);
    const all = try feedback.allComments(s.db, a, art.id);
    try testing.expect(all[0].submitted);
}

test "comment lines carry id, version, line range, quote and body" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c: artifacts.Comment = .{ .id = "cmt_1", .artifact_id = "art_1", .version = 2, .line_start = 2, .line_end = 3, .quote = "line two", .body = "fix line", .author = "user", .created_ns = 0, .submitted = false };
    var b: std.ArrayList(u8) = .empty;
    try format.writeComment(a, &b, c, true);
    try testing.expect(std.mem.find(u8, b.items, "[cmt_1] v2 lines 2-3 \"line two\": fix line (open)") != null);
}

test "review prompt body carries its artifact review ref" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = json.parse(a, "{\"text\":\"x\",\"artifact_review\":{\"artifact_id\":\"art_1\",\"version\":2,\"review_id\":\"rev_1\",\"comment_ids\":[\"cmt_1\",\"cmt_2\"]}}") catch return error.TestUnexpectedResult;
    const rr = artifacts.reviewRef(a, v) orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings("art_1", rr.artifact_id);
    try testing.expectEqual(@as(i64, 2), rr.version);
    try testing.expectEqualStrings("rev_1", rr.review_id);
    try testing.expectEqual(@as(usize, 2), rr.comment_ids.len);
    try testing.expectEqualStrings("cmt_1", rr.comment_ids[0]);
}
