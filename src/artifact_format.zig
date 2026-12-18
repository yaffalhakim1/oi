//! Model-facing text for artifact feedback, read results and update results.
//! Comments always carry id, version, line range, quote and body.

const std = @import("std");
const Allocator = std.mem.Allocator;
const json = @import("json.zig");
const artifacts = @import("artifacts.zig");
const feedback = @import("artifact_feedback.zig");

pub fn writeComment(a: Allocator, b: *std.ArrayList(u8), c: artifacts.Comment, state: bool) Allocator.Error!void {
    try b.print(a, "[{s}] v{d} ", .{ c.id, c.version });
    if (c.line_start <= 0) {
        try b.appendSlice(a, "general");
    } else if (c.line_end > c.line_start) {
        try b.print(a, "lines {d}-{d}", .{ c.line_start, c.line_end });
    } else try b.print(a, "line {d}", .{c.line_start});
    try b.print(a, " {f}: {s}", .{ json.fmtString(c.quote), c.body });
    if (state) try b.appendSlice(a, if (c.submitted) " (submitted)" else " (open)");
}

pub fn writeReview(a: Allocator, b: *std.ArrayList(u8), r: artifacts.Review) Allocator.Error!void {
    try b.print(a, "review {s}: {s} by {s} on v{d}", .{
        r.id, if (r.decision == .approve) "approve" else "reject (changes requested)", r.author, r.version,
    });
    if (r.note.len > 0) try b.print(a, " note {f}", .{json.fmtString(r.note)});
    if (r.prompt_event_id.len > 0) {
        try b.print(a, " delivered_event {f}", .{json.fmtString(r.prompt_event_id)});
    } else try b.appendSlice(a, " (not delivered)");
}

pub fn writeArtifactLine(a: Allocator, b: *std.ArrayList(u8), art: artifacts.Artifact) Allocator.Error!void {
    try b.print(a, "artifact {s} ({s}) {f} v{d} status {s}", .{
        art.id, art.kind.name(), json.fmtString(art.title), art.current_version, art.status.name(),
    });
    if (art.unsubmitted_comments > 0) try b.print(a, " open_comments {d}", .{art.unsubmitted_comments});
}

pub const FeedbackBuild = struct {
    text: []const u8,
    comment_ids: []const []const u8,
    review_ids: []const []const u8,
};

pub const feedback_budget: usize = 9_000;

/// The inner body for the turn-start `context` event. Turn.zig wraps this in
/// `gate.taintWrap` before appending it. The build stays within
/// `feedback_budget` bytes and returns the ids that actually appear.
pub fn feedbackBody(a: Allocator, items: []const feedback.Feedback) Allocator.Error!FeedbackBuild {
    var b: std.ArrayList(u8) = .empty;
    var cids: std.ArrayList([]const u8) = .empty;
    var rids: std.ArrayList([]const u8) = .empty;
    var omitted_comments: usize = 0;
    var omitted_reviews: usize = 0;
    const limit = feedback_budget - 256;
    try b.appendSlice(a, "Open artifact feedback for this session:");
    for (items) |item| {
        var head: std.ArrayList(u8) = .empty;
        try head.appendSlice(a, "\n\n");
        try writeArtifactLine(a, &head, item.artifact);
        if (b.items.len + head.items.len > limit) {
            omitted_comments += item.comments.len;
            if (item.review != null) omitted_reviews += 1;
            continue;
        }
        try b.appendSlice(a, head.items);
        if (item.review) |rv| {
            var line: std.ArrayList(u8) = .empty;
            try line.appendSlice(a, "\n  ");
            try writeReview(a, &line, rv);
            if (b.items.len + line.items.len <= limit) {
                try b.appendSlice(a, line.items);
                try rids.append(a, rv.id);
            } else omitted_reviews += 1;
        }
        if (item.comments.len > 0) {
            try b.appendSlice(a, "\n  Comments:");
            for (item.comments) |c| {
                var line: std.ArrayList(u8) = .empty;
                try line.appendSlice(a, "\n  ");
                try writeComment(a, &line, c, false);
                if (b.items.len + line.items.len > limit) {
                    omitted_comments += 1;
                    continue;
                }
                try b.appendSlice(a, line.items);
                try cids.append(a, c.id);
            }
        }
    }
    if (omitted_comments > 0 or omitted_reviews > 0) {
        try b.print(a, "\n... omitted {d} comments and {d} reviews (read the artifact for the rest)", .{ omitted_comments, omitted_reviews });
    }
    return .{
        .text = try b.toOwnedSlice(a),
        .comment_ids = try cids.toOwnedSlice(a),
        .review_ids = try rids.toOwnedSlice(a),
    };
}

/// Appends a comment block for a tool result, keeping the whole text within
/// `budget` bytes and noting how many comments were omitted.
pub fn appendCommentSection(a: Allocator, b: *std.ArrayList(u8), heading: []const u8, items: []const artifacts.Comment, budget: usize, state: bool) Allocator.Error!void {
    if (items.len == 0) return;
    const start_len = b.items.len;
    try b.print(a, "\n\n{s}:", .{heading});
    var shown: usize = 0;
    for (items) |c| {
        var line: std.ArrayList(u8) = .empty;
        try writeComment(a, &line, c, state);
        if (b.items.len + line.items.len + 1 > start_len + budget) break;
        try b.appendSlice(a, "\n  ");
        try b.appendSlice(a, line.items);
        shown += 1;
    }
    if (shown < items.len) try b.print(a, "\n  ... {d} more comments omitted", .{items.len - shown});
}
