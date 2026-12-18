//! Artifact domains: kinds, limits, media types, and the records the API
//! and clients share. Pure data rules, no store or kernel imports.

const std = @import("std");
const json = @import("json.zig");

pub const max_title = 200;
pub const max_summary = 2048;
pub const max_comment = 4096;
pub const max_quote = 1024;
pub const max_body = 16 * 1024 * 1024;
pub const max_version = 1_000_000;

pub const Kind = enum {
    plan,
    walkthrough,
    diff,
    diagram,
    image,
    html,
    text,

    pub fn name(k: Kind) []const u8 {
        return @tagName(k);
    }
};

pub const Status = enum {
    draft,
    pending_review,
    approved,
    rejected,

    pub fn name(s: Status) []const u8 {
        return @tagName(s);
    }
};

pub const Decision = enum {
    approve,
    reject,

    pub fn name(d: Decision) []const u8 {
        return @tagName(d);
    }
};

pub const Artifact = struct {
    id: []const u8,
    session_id: []const u8,
    root_session_id: []const u8,
    kind: Kind,
    title: []const u8,
    status: Status,
    current_version: i64,
    created_ns: i64,
    updated_ns: i64,
    version: Version,
    comments: i64,
    unsubmitted_comments: i64,
};

pub const Version = struct {
    artifact_id: []const u8,
    version: i64,
    media_type: []const u8,
    size: i64,
    summary: []const u8,
    created_ns: i64,
    created_by: []const u8,
};

pub const Comment = struct {
    id: []const u8,
    artifact_id: []const u8,
    version: i64,
    line_start: i64,
    line_end: i64,
    quote: []const u8,
    body: []const u8,
    author: []const u8,
    created_ns: i64,
    submitted: bool,
};

pub const Review = struct {
    id: []const u8,
    artifact_id: []const u8,
    version: i64,
    decision: Decision,
    note: []const u8,
    author: []const u8,
    created_ns: i64,
    prompt_event_id: []const u8,
};

/// Identifies the review a prompt came from, so a queued review prompt marks
/// its comments and review row only when it becomes a real turn.
pub const ReviewRef = struct {
    artifact_id: []const u8,
    version: i64,
    review_id: []const u8,
    comment_ids: []const []const u8 = &.{},
};

/// Reads an `artifact_review` object carried by a review prompt body.
/// `comment_ids` lists exactly the comments that went into the prompt.
pub fn reviewRef(a: std.mem.Allocator, v: json.Value) ?ReviewRef {
    const o = json.get(v, "artifact_review") orelse return null;
    const aid = json.str(o, "artifact_id");
    const rid = json.str(o, "review_id");
    const ver = json.intOr(o, "version", 0);
    if (aid.len == 0 or rid.len == 0 or ver <= 0) return null;
    var ids: std.ArrayList([]const u8) = .empty;
    for (json.arr(o, "comment_ids")) |item| {
        const cid = json.asStr(item) orelse continue;
        if (cid.len == 0) continue;
        ids.append(a, cid) catch return null;
    }
    return .{ .artifact_id = aid, .version = ver, .review_id = rid, .comment_ids = ids.toOwnedSlice(a) catch return null };
}

pub fn parseKind(s: []const u8) ?Kind {
    return std.meta.stringToEnum(Kind, s);
}

pub fn parseStatus(s: []const u8) ?Status {
    return std.meta.stringToEnum(Status, s);
}

pub fn parseDecision(s: []const u8) ?Decision {
    return std.meta.stringToEnum(Decision, s);
}

pub fn defaultMediaType(k: Kind) []const u8 {
    return switch (k) {
        .plan, .walkthrough => "text/markdown",
        .diff => "text/x-diff",
        .diagram => "text/vnd.mermaid",
        .html => "text/html",
        .text => "text/plain",
        .image => "image/png",
    };
}

pub fn imageMediaTypes() []const []const u8 {
    return &.{ "image/png", "image/jpeg", "image/gif", "image/webp", "image/svg+xml" };
}

/// The canonical media type for `kind`, or null when `requested` is empty
/// for an image or does not match the kind's allowed set.
pub fn resolveMediaType(k: Kind, requested: []const u8) ?[]const u8 {
    const raw = trimMediaParams(requested);
    if (k == .image) {
        if (raw.len == 0) return null;
        for (imageMediaTypes()) |mt| if (std.ascii.eqlIgnoreCase(raw, mt)) return mt;
        return null;
    }
    const want = defaultMediaType(k);
    if (raw.len == 0) return want;
    if (!std.ascii.eqlIgnoreCase(raw, want)) return null;
    return want;
}

fn trimMediaParams(mt: []const u8) []const u8 {
    const end = std.mem.findScalar(u8, mt, ';') orelse mt.len;
    return std.mem.trim(u8, mt[0..end], " \t\r\n");
}

pub fn defaultReview(k: Kind) bool {
    return k == .plan or k == .walkthrough;
}

pub fn maxSize(k: Kind) usize {
    return switch (k) {
        .diagram => 256 * 1024,
        .image => 10 * 1024 * 1024,
        .plan, .walkthrough, .diff, .html, .text => 1024 * 1024,
    };
}

pub fn isText(k: Kind) bool {
    return k != .image;
}

pub fn isMarkdown(k: Kind) bool {
    return k == .plan or k == .walkthrough or k == .text;
}

pub fn lineCount(data: []const u8) usize {
    if (data.len == 0) return 1;
    return std.mem.countScalar(u8, data, '\n') + 1;
}

pub fn titleError(title: []const u8) ?[]const u8 {
    const t = std.mem.trim(u8, title, " \t\r\n");
    if (t.len == 0) return "title is required";
    if (t.len > max_title) return "title is over 200 bytes";
    return null;
}

pub fn summaryError(summary: []const u8) ?[]const u8 {
    if (summary.len > max_summary) return "summary is over 2 KiB";
    return null;
}

pub fn contentError(k: Kind, data: []const u8) ?[]const u8 {
    if (data.len > maxSize(k)) return "content is over the size limit for this kind";
    if (isText(k)) {
        if (std.mem.findScalar(u8, data, 0) != null) return "text content contains a NUL byte";
    }
    return null;
}

pub fn commentBodyError(body: []const u8) ?[]const u8 {
    const t = std.mem.trim(u8, body, " \t\r\n");
    if (t.len == 0) return "comment body is required";
    if (body.len > max_comment) return "comment body is over 4 KiB";
    return null;
}

pub fn quoteError(quote: []const u8) ?[]const u8 {
    if (quote.len > max_quote) return "quote is over 1 KiB";
    return null;
}

pub fn noteError(note: []const u8) ?[]const u8 {
    if (note.len > max_comment) return "note is over 4 KiB";
    return null;
}

/// Validates a comment's line range against `data`. A line-less comment uses
/// 0/0. Text kinds allow 1..lineCount.
pub fn lineRangeError(k: Kind, data: []const u8, line_start: i64, line_end_in: i64) ?[]const u8 {
    if (line_start < 0 or line_end_in < 0) return "line numbers must not be negative";
    if (line_start == 0) {
        if (line_end_in != 0) return "line_end needs line_start";
        return null;
    }
    if (!isText(k)) return "image artifacts do not support line comments";
    const end = if (line_end_in == 0) line_start else line_end_in;
    if (end < line_start) return "line_end must be at least line_start";
    const count = lineCount(data);
    if (@as(usize, @intCast(end)) > count) return "comment line is outside the artifact version";
    return null;
}

pub fn extensionFor(media_type: []const u8) []const u8 {
    const mt = trimMediaParams(media_type);
    if (std.ascii.eqlIgnoreCase(mt, "text/markdown")) return "md";
    if (std.ascii.eqlIgnoreCase(mt, "text/plain")) return "txt";
    if (std.ascii.eqlIgnoreCase(mt, "text/html")) return "html";
    if (std.ascii.eqlIgnoreCase(mt, "text/x-diff")) return "diff";
    if (std.ascii.eqlIgnoreCase(mt, "text/vnd.mermaid")) return "mmd";
    if (std.ascii.eqlIgnoreCase(mt, "image/png")) return "png";
    if (std.ascii.eqlIgnoreCase(mt, "image/jpeg")) return "jpg";
    if (std.ascii.eqlIgnoreCase(mt, "image/gif")) return "gif";
    if (std.ascii.eqlIgnoreCase(mt, "image/webp")) return "webp";
    if (std.ascii.eqlIgnoreCase(mt, "image/svg+xml")) return "svg";
    return "bin";
}

const testing = std.testing;

test "kinds and media types" {
    try testing.expectEqualStrings("text/markdown", resolveMediaType(.plan, "").?);
    try testing.expectEqualStrings("text/markdown", resolveMediaType(.plan, "text/markdown; charset=utf-8").?);
    try testing.expect(resolveMediaType(.plan, "text/plain") == null);
    try testing.expect(resolveMediaType(.image, "") == null);
    try testing.expectEqualStrings("image/png", resolveMediaType(.image, "image/png").?);
    try testing.expect(resolveMediaType(.image, "image/bmp") == null);
}

test "defaults, limits and line checks" {
    try testing.expect(defaultReview(.plan));
    try testing.expect(defaultReview(.walkthrough));
    try testing.expect(!defaultReview(.diff));
    try testing.expectEqual(@as(usize, 256 * 1024), maxSize(.diagram));
    try testing.expectEqual(@as(usize, 10 * 1024 * 1024), maxSize(.image));
    try testing.expectEqual(@as(usize, 1), lineCount(""));
    try testing.expectEqual(@as(usize, 3), lineCount("a\nb\nc"));
    try testing.expect(lineRangeError(.plan, "a\nb\n", 2, 2) == null);
    try testing.expect(lineRangeError(.plan, "a\nb\n", 0, 0) == null);
    try testing.expect(lineRangeError(.plan, "a\nb\n", 0, 2) != null);
    try testing.expect(lineRangeError(.plan, "a\nb\n", 4, 4) != null);
    try testing.expect(lineRangeError(.image, "bytes", 1, 1) != null);
    try testing.expect(lineRangeError(.diff, "a\nb", 2, 1) != null);
}

test "text field checks" {
    try testing.expect(titleError("") != null);
    try testing.expect(titleError("Plan") == null);
    try testing.expect(summaryError("ok") == null);
    try testing.expect(commentBodyError("  ") != null);
    try testing.expect(commentBodyError("Use the helper") == null);
    try testing.expect(quoteError("short") == null);
    try testing.expect(contentError(.text, "hello") == null);
    try testing.expect(contentError(.text, "a\x00b") != null);
    try testing.expectEqualStrings("md", extensionFor("text/markdown"));
    try testing.expectEqualStrings("bin", extensionFor("application/octet-stream"));
}
