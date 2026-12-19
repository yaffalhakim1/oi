//! Event log -> transcript projection.
//!
//! The store keeps an append-only event tree. Clients want a document view:
//! messages in order, each with parts. This module does that mapping and
//! nothing else, so it stays testable without a store or a kernel.
//!
//! Only conversational events become messages. Bookkeeping events
//! (`tools_activated`, `plugin_load`, `plugin_reload`, `agent_spawn`,
//! `compaction` handled below, `steer` treated as user input) are skipped,
//! except that `compaction` becomes a system message so a client can show
//! where history was summarised and `agent_report` becomes a report message so
//! the parent transcript shows a sub-agent's result.

const std = @import("std");
const Allocator = std.mem.Allocator;
const json = @import("../json.zig");

pub const Event = struct {
    id: []const u8,
    kind: []const u8,
    ts_ns: i128,
    tokens_in: i64 = 0,
    tokens_out: i64 = 0,
    /// The stored JSON payload. May be empty.
    payload: []const u8,
};

pub const Options = struct {
    /// First event index included (inclusive).
    start: usize = 0,
    /// At most this many messages. 0 means no limit.
    max: usize = 0,
    /// Exclusive upper bound for the event index; null means the slice end.
    end: ?usize = null,
    /// Take the last `max` messages in [start, end) instead of the first.
    /// The response adds `prev_seq`, the `before_seq` value for the next older
    /// page, or null when no older message exists.
    backward: bool = false,
};

const max_part_text = 4 * 1024 * 1024;

/// Renders `events` as `{"messages":[...]}`. Owned by `a`.
pub fn project(a: Allocator, events: []const Event, opts: Options) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(a);
    const w = &aw.writer;

    // A tool result may appear after the assistant event that called it, so
    // resolve call ids in a first pass.
    var results: std.StringHashMapUnmanaged(Result) = .empty;
    defer {
        var it = results.iterator();
        while (it.next()) |e| {
            a.free(e.key_ptr.*);
            a.free(e.value_ptr.output);
        }
        results.deinit(a);
    }
    for (events) |ev| {
        if (!std.mem.eql(u8, ev.kind, "tool_result")) continue;
        const v = json.parseOrNull(a, ev.payload) orelse continue;
        const id = json.str(v, "tool_use_id");
        if (id.len == 0) continue;
        const owned_id = a.dupe(u8, id) catch continue;
        const output = a.dupe(u8, json.str(v, "content")) catch {
            a.free(owned_id);
            continue;
        };
        const gop = results.getOrPut(a, owned_id) catch {
            a.free(owned_id);
            a.free(output);
            continue;
        };
        if (gop.found_existing) {
            a.free(owned_id);
            a.free(output);
            continue;
        }
        gop.value_ptr.* = .{ .output = output, .is_error = json.boolean(v, "is_error") };
    }

    try w.writeAll("{\"messages\":[");
    var n: usize = 0;
    const end = @min(opts.end orelse events.len, events.len);
    const start = @min(opts.start, end);
    if (opts.backward) {
        var picked: std.ArrayList(usize) = .empty;
        defer picked.deinit(a);
        var i = end;
        while (i > start and (opts.max == 0 or picked.items.len < opts.max)) {
            i -= 1;
            if (includedRole(a, events[i]) != null) try picked.append(a, i);
        }
        std.mem.reverse(usize, picked.items);
        for (picked.items) |idx| {
            const ev = events[idx];
            const role = includedRole(a, ev) orelse continue;
            const v = json.parseOrNull(a, ev.payload) orelse json.emptyObject();
            if (n > 0) try w.writeByte(',');
            try renderMessage(w, ev, idx, role, v, &results);
            n += 1;
        }
        var prev: ?usize = null;
        if (picked.items.len > 0) {
            const first = picked.items[0];
            var j = first;
            while (j > start) {
                j -= 1;
                if (includedRole(a, events[j]) != null) {
                    prev = first;
                    break;
                }
            }
        }
        try w.writeAll("],\"prev_seq\":");
        if (prev) |p| try w.print("{d}", .{p}) else try w.writeAll("null");
        try w.writeAll("}");
    } else {
        for (events[start..end], start..) |ev, idx| {
            if (opts.max > 0 and n >= opts.max) break;
            const role = includedRole(a, ev) orelse continue;
            const v = json.parseOrNull(a, ev.payload) orelse json.emptyObject();
            if (n > 0) try w.writeByte(',');
            try renderMessage(w, ev, idx, role, v, &results);
            n += 1;
        }
        try w.writeAll("]}");
    }
    return aw.written();
}

const Role = enum { user, assistant, system, report };

fn roleOf(kind: []const u8) ?Role {
    if (std.mem.eql(u8, kind, "user") or std.mem.eql(u8, kind, "steer") or std.mem.eql(u8, kind, "context")) return .user;
    if (std.mem.eql(u8, kind, "assistant")) return .assistant;
    if (std.mem.eql(u8, kind, "compaction")) return .system;
    if (std.mem.eql(u8, kind, "error")) return .system;
    if (std.mem.eql(u8, kind, "instructions")) return .system;
    if (std.mem.eql(u8, kind, "agent_report")) return .report;
    return null;
}

/// The role of a message this event produces, or null for bookkeeping events
/// and for an assistant refusal, which the transcript drops.
fn includedRole(a: Allocator, ev: Event) ?Role {
    const role = roleOf(ev.kind) orelse return null;
    if (role == .assistant) {
        const v = json.parseOrNull(a, ev.payload) orelse json.emptyObject();
        if (std.mem.eql(u8, json.str(v, "stop_reason"), "refusal")) return null;
    }
    return role;
}

const Result = struct { output: []const u8, is_error: bool };

fn renderMessage(
    w: *std.Io.Writer,
    ev: Event,
    idx: usize,
    role: Role,
    v: json.Value,
    results: *const std.StringHashMapUnmanaged(Result),
) !void {
    try w.print("{{\"id\":\"msg_{s}\",\"seq\":{d},\"role\":{f},\"created_ns\":{d}", .{
        ev.id, idx, json.fmtString(@tagName(role)), ev.ts_ns,
    });
    if (role == .assistant) {
        try w.print(",\"usage\":{{\"input\":{d},\"output\":{d}}}", .{ ev.tokens_in, ev.tokens_out });
        const model = json.str(v, "model");
        if (model.len > 0) try w.print(",\"model\":{f}", .{json.fmtString(model)});
    }
    if (role == .user) {
        // What the turn ran with, so a client can mark a model or variant switch.
        const model = json.str(v, "model");
        if (model.len > 0) try w.print(",\"model\":{f}", .{json.fmtString(model)});
        const effort = json.str(v, "effort");
        if (effort.len > 0) try w.print(",\"effort\":{f}", .{json.fmtString(effort)});
        if (v != .null) if (json.get(v, "fast") != null) try w.print(",\"fast\":{}", .{json.boolean(v, "fast")});
    }
    if (role == .report) {
        const agent = json.str(v, "agent");
        if (agent.len > 0) try w.print(",\"agent\":{f}", .{json.fmtString(agent)});
        const status = json.str(v, "status");
        if (status.len > 0) try w.print(",\"status\":{f}", .{json.fmtString(status)});
        const description = json.str(v, "description");
        if (description.len > 0) try w.print(",\"description\":{f}", .{json.fmtString(description)});
        const child = json.str(v, "agent_id");
        if (child.len > 0) try w.print(",\"child\":{f}", .{json.fmtString(child)});
        const footer = json.str(v, "footer");
        if (footer.len > 0) try w.print(",\"footer\":{f}", .{json.fmtString(footer)});
    }
    try w.writeAll(",\"parts\":[");
    var p: usize = 0;

    if (role == .user) {
        const text = json.str(v, "text");
        if (text.len > 0) {
            try renderTextPart(w, ev.id, p, "text", text);
            p += 1;
        }
    } else if (role == .system) {
        const text = json.str(v, "text");
        if (text.len > 0) {
            try renderTextPart(w, ev.id, p, "text", text);
            p += 1;
        }
    } else if (role == .report) {
        const text = json.str(v, "report");
        if (text.len > 0) {
            try renderTextPart(w, ev.id, p, "text", text);
            p += 1;
        }
    } else {
        for (json.items(json.get(v, "content") orelse .null)) |blk| {
            const t = json.str(blk, "type");
            if (std.mem.eql(u8, t, "text")) {
                try renderTextPart(w, ev.id, p, "text", json.str(blk, "text"));
                p += 1;
            } else if (std.mem.eql(u8, t, "thinking") or std.mem.eql(u8, t, "redacted_thinking")) {
                // redacted reasoning carries no text: keep the part, not the bytes
                const text = json.str(blk, "thinking");
                try renderTextPart(w, ev.id, p, "reasoning", text);
                p += 1;
            } else if (std.mem.eql(u8, t, "tool_use")) {
                try renderToolPart(w, blk, ev.id, p, results);
                p += 1;
            }
        }
    }

    // Attached images and files ride beside the text on user events. New events
    // carry a metadata list (name, path, media type, size); older events only
    // have block types.
    if (role == .user) {
        const meta = json.arr(v, "files");
        if (meta.len > 0) {
            for (meta) |f| {
                try renderUserFilePart(w, ev.id, p, f);
                p += 1;
            }
        } else for (json.arr(v, "blocks")) |blk| {
            const t = json.str(blk, "type");
            if (std.mem.eql(u8, t, "image") or std.mem.eql(u8, t, "file")) {
                if (p > 0) try w.writeByte(',');
                try w.print("{{\"id\":\"prt_{s}_{d}\",\"type\":{f}}}", .{ ev.id, p, json.fmtString(t) });
                p += 1;
            }
        }
    }

    try w.writeAll("]}");
}

fn renderUserFilePart(w: *std.Io.Writer, ev_id: []const u8, idx: usize, f: json.Value) std.Io.Writer.Error!void {
    if (idx > 0) try w.writeByte(',');
    const kind = json.str(f, "kind");
    const part_type = if (std.mem.eql(u8, kind, "image")) "image" else "file";
    const name = json.str(f, "name");
    try w.print("{{\"id\":\"prt_{s}_{d}\",\"type\":\"{s}\",\"name\":{f}", .{
        ev_id, idx, part_type, json.fmtString(name),
    });
    const path = json.str(f, "path");
    if (path.len > 0) try w.print(",\"path\":{f}", .{json.fmtString(path)});
    const media_type = json.str(f, "media_type");
    if (media_type.len > 0) try w.print(",\"media_type\":{f}", .{json.fmtString(media_type)});
    if (json.get(f, "bytes")) |b| if (b == .integer) try w.print(",\"bytes\":{d}", .{b.integer});
    try w.writeAll("}");
}

fn renderTextPart(w: *std.Io.Writer, ev_id: []const u8, idx: usize, kind: []const u8, text: []const u8) std.Io.Writer.Error!void {
    if (idx > 0) try w.writeByte(',');
    const shown = if (text.len > max_part_text) text[0..max_part_text] else text;
    try w.print("{{\"id\":\"prt_{s}_{d}\",\"type\":{f},\"text\":{f}", .{
        ev_id, idx, json.fmtString(kind), json.fmtString(shown),
    });
    if (shown.len != text.len) try w.writeAll(",\"truncated\":true");
    try w.writeAll("}");
}

fn renderToolPart(w: *std.Io.Writer, blk: json.Value, ev_id: []const u8, idx: usize, results: *const std.StringHashMapUnmanaged(Result)) !void {
    if (idx > 0) try w.writeByte(',');
    const id = json.str(blk, "id");
    const name = json.str(blk, "name");
    try w.print("{{\"id\":\"prt_{s}_{d}\",\"type\":\"tool\",\"call_id\":{f},\"name\":{f}", .{
        ev_id, idx, json.fmtString(id), json.fmtString(name),
    });
    if (results.get(id)) |r| {
        try w.print(",\"state\":{f},\"output\":{f}", .{
            json.fmtString(if (r.is_error) "failed" else "completed"), json.fmtString(r.output),
        });
    } else {
        try w.writeAll(",\"state\":\"running\"");
    }
    const input = json.get(blk, "input") orelse .null;
    try w.writeAll(",\"input\":");
    try w.print("{f}", .{json.fmtValue(input)});
    try w.writeAll("}");
}

// ---- tests ------------------------------------------------------------------

const testing = std.testing;

fn projectToString(a: Allocator, events: []const Event, opts: Options) ![]u8 {
    return project(a, events, opts);
}

test "user and assistant become messages with parts" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const events = [_]Event{
        .{ .id = "e1", .kind = "user", .ts_ns = 1, .payload = "{\"text\":\"fix it\"}" },
        .{ .id = "e2", .kind = "assistant", .ts_ns = 2, .tokens_in = 10, .tokens_out = 5, .payload =
        \\{"model":"m","content":[{"type":"thinking","thinking":"hm"},{"type":"text","text":"ok"},{"type":"tool_use","id":"t1","name":"read","input":{"path":"a.zig"}}]}
        },
        .{ .id = "e3", .kind = "tool_result", .ts_ns = 3, .payload = "{\"tool_use_id\":\"t1\",\"content\":\"file body\"}" },
    };
    const out = try projectToString(a, &events, .{});
    try testing.expect(std.mem.find(u8, out, "\"role\":\"user\"") != null);
    try testing.expect(std.mem.find(u8, out, "\"type\":\"reasoning\"") != null);
    try testing.expect(std.mem.find(u8, out, "\"state\":\"completed\"") != null);
    try testing.expect(std.mem.find(u8, out, "\"output\":\"file body\"") != null);
    try testing.expect(std.mem.find(u8, out, "\"seq\":1") != null);
    try testing.expect(std.mem.find(u8, out, "\"input\":{\"path\":\"a.zig\"}") != null);
}

test "an unanswered tool call stays running" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const events = [_]Event{
        .{ .id = "e1", .kind = "assistant", .ts_ns = 1, .payload = "{\"content\":[{\"type\":\"tool_use\",\"id\":\"t9\",\"name\":\"bash\",\"input\":{}}]}" },
    };
    const out = try projectToString(a, &events, .{});
    try testing.expect(std.mem.find(u8, out, "\"state\":\"running\"") != null);
}

test "failed tool result marks the part failed" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const events = [_]Event{
        .{ .id = "e1", .kind = "assistant", .ts_ns = 1, .payload = "{\"content\":[{\"type\":\"tool_use\",\"id\":\"t1\",\"name\":\"read\",\"input\":{}}]}" },
        .{ .id = "e2", .kind = "tool_result", .ts_ns = 2, .payload = "{\"tool_use_id\":\"t1\",\"content\":\"denied\",\"is_error\":true}" },
    };
    const out = try projectToString(a, &events, .{});
    try testing.expect(std.mem.find(u8, out, "\"state\":\"failed\"") != null);
}

test "bookkeeping events are not messages" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const events = [_]Event{
        .{ .id = "e1", .kind = "tools_activated", .ts_ns = 1, .payload = "{\"names\":[\"read\"]}" },
        .{ .id = "e2", .kind = "plugin_load", .ts_ns = 2, .payload = "{}" },
        .{ .id = "e3", .kind = "agent_spawn", .ts_ns = 3, .payload = "{}" },
    };
    const out = try projectToString(a, &events, .{});
    try testing.expectEqualStrings("{\"messages\":[]}", out);
}

test "refused assistant output is dropped" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const events = [_]Event{
        .{ .id = "e1", .kind = "assistant", .ts_ns = 1, .payload = "{\"stop_reason\":\"refusal\",\"content\":[{\"type\":\"text\",\"text\":\"no\"}]}" },
    };
    const out = try projectToString(a, &events, .{});
    try testing.expectEqualStrings("{\"messages\":[]}", out);
}

test "start and max window the projection" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const events = [_]Event{
        .{ .id = "e1", .kind = "user", .ts_ns = 1, .payload = "{\"text\":\"a\"}" },
        .{ .id = "e2", .kind = "user", .ts_ns = 2, .payload = "{\"text\":\"b\"}" },
        .{ .id = "e3", .kind = "user", .ts_ns = 3, .payload = "{\"text\":\"c\"}" },
    };
    const out = try projectToString(a, &events, .{ .start = 1, .max = 1 });
    try testing.expect(std.mem.find(u8, out, "\"b\"") != null);
    try testing.expect(std.mem.find(u8, out, "\"a\"") == null);
    try testing.expect(std.mem.find(u8, out, "\"c\"") == null);
}

test "agent report becomes a report message" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const events = [_]Event{
        .{ .id = "e1", .kind = "agent_spawn", .ts_ns = 1, .payload = "{\"child\":\"s_child\"}" },
        .{ .id = "e2", .kind = "agent_report", .ts_ns = 2, .payload =
        \\{"agent_id":"s_child","agent":"explore","description":"search the docs","status":"end_turn","report":"found it","footer":"[agent explore]"}
        },
    };
    const out = try projectToString(a, &events, .{});
    try testing.expect(std.mem.find(u8, out, "\"role\":\"report\"") != null);
    try testing.expect(std.mem.find(u8, out, "\"agent\":\"explore\"") != null);
    try testing.expect(std.mem.find(u8, out, "\"status\":\"end_turn\"") != null);
    try testing.expect(std.mem.find(u8, out, "\"description\":\"search the docs\"") != null);
    try testing.expect(std.mem.find(u8, out, "\"child\":\"s_child\"") != null);
    try testing.expect(std.mem.find(u8, out, "\"text\":\"found it\"") != null);
    try testing.expect(std.mem.find(u8, out, "\"agent_spawn\"") == null);
}

test "backward paging returns the last messages and prev_seq" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const events = [_]Event{
        .{ .id = "e0", .kind = "user", .ts_ns = 1, .payload = "{\"text\":\"a\"}" },
        .{ .id = "e1", .kind = "assistant", .ts_ns = 2, .payload = "{\"content\":[{\"type\":\"text\",\"text\":\"ok\"}]}" },
        .{ .id = "e2", .kind = "user", .ts_ns = 3, .payload = "{\"text\":\"b\"}" },
        .{ .id = "e3", .kind = "tool_result", .ts_ns = 4, .payload = "{\"tool_use_id\":\"t1\"}" },
        .{ .id = "e4", .kind = "user", .ts_ns = 5, .payload = "{\"text\":\"c\"}" },
    };
    const last = try projectToString(a, &events, .{ .max = 2, .backward = true });
    try testing.expect(std.mem.find(u8, last, "\"text\":\"b\"") != null);
    try testing.expect(std.mem.find(u8, last, "\"text\":\"c\"") != null);
    try testing.expect(std.mem.find(u8, last, "\"text\":\"a\"") == null);
    try testing.expect(std.mem.find(u8, last, "\"prev_seq\":2") != null);
    const older = try projectToString(a, &events, .{ .max = 2, .end = 2, .backward = true });
    try testing.expect(std.mem.find(u8, older, "\"text\":\"a\"") != null);
    try testing.expect(std.mem.find(u8, older, "\"text\":\"ok\"") != null);
    try testing.expect(std.mem.find(u8, older, "\"prev_seq\":null") != null);
    try testing.expect(std.mem.find(u8, older, "\"text\":\"b\"") == null);
}

test "user file metadata becomes detailed parts" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const events = [_]Event{
        .{ .id = "e1", .kind = "user", .ts_ns = 1, .payload =
        \\{"text":"look","blocks":[{"type":"image"},{"type":"text"}],"files":[{"name":"a.png","path":"a.png","media_type":"image/png","bytes":12,"kind":"image"},{"name":"notes.md","path":"notes.md","media_type":"text/markdown","bytes":34,"kind":"text"},{"name":"x.bin","media_type":"application/octet-stream","bytes":56,"kind":"file"}]}
        },
    };
    const out = try projectToString(a, &events, .{});
    try testing.expect(std.mem.find(u8, out, "\"type\":\"image\",\"name\":\"a.png\",\"path\":\"a.png\",\"media_type\":\"image/png\",\"bytes\":12") != null);
    try testing.expect(std.mem.find(u8, out, "\"type\":\"file\",\"name\":\"notes.md\",\"path\":\"notes.md\",\"media_type\":\"text/markdown\",\"bytes\":34") != null);
    try testing.expect(std.mem.find(u8, out, "\"type\":\"file\",\"name\":\"x.bin\",\"media_type\":\"application/octet-stream\",\"bytes\":56") != null);
}

test "user blocks without metadata keep legacy parts" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const events = [_]Event{
        .{ .id = "e1", .kind = "user", .ts_ns = 1, .payload = "{\"text\":\"hi\",\"blocks\":[{\"type\":\"image\"},{\"type\":\"text\",\"text\":\"x\"},{\"type\":\"file\"}]}" },
    };
    const out = try projectToString(a, &events, .{});
    try testing.expect(std.mem.find(u8, out, "{\"id\":\"prt_e1_1\",\"type\":\"image\"}") != null);
    try testing.expect(std.mem.find(u8, out, "{\"id\":\"prt_e1_2\",\"type\":\"file\"}") != null);
    try testing.expect(std.mem.find(u8, out, "\"name\"") == null);
}

test "empty payload does not crash" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const events = [_]Event{
        .{ .id = "e1", .kind = "user", .ts_ns = 1, .payload = "" },
        .{ .id = "e2", .kind = "tool_result", .ts_ns = 2, .payload = "not json" },
    };
    const out = try projectToString(a, &events, .{});
    try testing.expect(std.mem.find(u8, out, "\"messages\":[") != null);
}
