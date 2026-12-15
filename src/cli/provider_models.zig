//! `oi models --refresh <provider>`: asks the provider's own `/models`
//! endpoint for its current list and adds the ids the catalog does not know
//! yet. A new id gets the catalog defaults (128k context, 16k output, the
//! provider's API and base URL), so it is usable at once.

const std = @import("std");
const oi = @import("oi");
const util = oi.util;
const json = oi.json;
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Result = struct {
    before: usize,
    after: usize,
    added: []const []const u8,
};

pub const Error = error{
    NoProvider,
    NoCredential,
    FetchFailed,
    HttpStatus,
    BadReply,
    NoCache,
    WriteFailed,
} || Allocator.Error;

pub fn refresh(k: *oi.Kernel, a: Allocator, id: []const u8) Error!Result {
    const p = k.catalog.providers.get(id) orelse return error.NoProvider;
    const probe: oi.catalog.Model = .{ .provider = id, .id = "", .api = p.api, .base_url = p.base_url };
    var why: []const u8 = "";
    const cred = oi.llm.credential(k, a, probe, &why) catch return error.NoCredential;
    if (cred.value.len == 0) return error.NoCredential;
    const base = std.mem.trimEnd(u8, p.base_url, "/");
    if (base.len == 0) return error.NoProvider;
    const url = try std.fmt.allocPrint(a, "{s}/models", .{base});
    const bearer = cred.bearer or p.api == .openai_completions;
    const header: oi.transport.Header = if (bearer)
        .{ .name = "authorization", .value = try std.fmt.allocPrint(a, "Bearer {s}", .{cred.value}) }
    else
        .{ .name = "x-api-key", .value = cred.value };
    const res = oi.transport.fetch(k, a, .{
        .url = url,
        .headers = &.{header},
        .max_bytes = 16 << 20,
    }) catch return error.FetchFailed;
    if (res.status != 200) return error.HttpStatus;

    const root = json.parseOrNull(a, res.body) orelse return error.BadReply;
    var ids: std.ArrayList([]const u8) = .empty;
    for (json.arr(root, "data")) |item| try collect(a, &ids, item);
    for (json.arr(root, "models")) |item| try collect(a, &ids, item);
    if (ids.items.len == 0) return error.BadReply;

    const cache = try oi.catalog.cachePath(a, k.env);
    const data = util.readFile(a, k.io, cache, 64 << 20) orelse return error.NoCache;
    var doc = json.parseOrNull(a, data) orelse return error.NoCache;
    var pv = json.get(doc, id) orelse return error.NoCache;
    var models = json.get(pv, "models") orelse json.emptyObject();
    const before = models.object.count();
    var added: std.ArrayList([]const u8) = .empty;
    for (ids.items) |mid| {
        if (json.get(models, mid) != null) continue;
        // oi sends chat requests only: an image, video, speech or embedding
        // model in the list would fail on the first prompt.
        if (!isChatModel(mid)) continue;
        var mv = json.emptyObject();
        try mv.object.put(a, "name", .{ .string = mid });
        try models.object.put(a, mid, mv);
        try added.append(a, mid);
    }
    if (added.items.len > 0) {
        try pv.object.put(a, "models", models);
        try doc.object.put(a, id, pv);
        const out = try json.stringifyOpts(a, doc, .{ .pretty = true });
        const tmp = try std.fmt.allocPrint(a, "{s}.tmp", .{cache});
        util.writeFile(k.io, tmp, try std.mem.concat(a, u8, &.{ out, "\n" })) catch return error.WriteFailed;
        Io.Dir.cwd().rename(tmp, Io.Dir.cwd(), cache, k.io) catch return error.WriteFailed;
        k.reloadCatalog();
    }
    return .{ .before = before, .after = models.object.count(), .added = added.items };
}

/// The provider lists every model it serves; oi can use only chat ones. The
/// names are the only signal the endpoint gives.
fn isChatModel(id: []const u8) bool {
    const media = [_][]const u8{ "image", "video", "tts", "whisper", "veo", "lyria", "banana", "imagine", "embed", "rerank", "moderation", "audio", "voice" };
    for (media) |word| {
        if (std.ascii.findIgnoreCase(id, word) != null) return false;
    }
    return true;
}

/// One entry: a bare id or an object with an id.
fn collect(a: Allocator, out: *std.ArrayList([]const u8), item: json.Value) Allocator.Error!void {
    const id = switch (item) {
        .string => |s| s,
        .object => json.str(item, "id"),
        else => "",
    };
    if (id.len == 0) return;
    for (out.items) |have| if (std.mem.eql(u8, have, id)) return;
    try out.append(a, try a.dupe(u8, id));
}

test "media ids are not chat models" {
    try std.testing.expect(isChatModel("deepseek-v4-1-flash"));
    try std.testing.expect(isChatModel("claude-opus-5"));
    try std.testing.expect(!isChatModel("gpt-image-2"));
    try std.testing.expect(!isChatModel("whisper-large-v3-turbo"));
    try std.testing.expect(!isChatModel("nano-banana-pro"));
}
