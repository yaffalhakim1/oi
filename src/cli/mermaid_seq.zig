//! Sequence diagrams: the fenced text becomes participants and messages, and
//! is drawn as lifelines with arrows.
//!
//! The parser only needs the participant order and the message list; the
//! drawing code then owns every column decision.

const std = @import("std");
const draw = @import("mermaid_canvas.zig");
const Allocator = std.mem.Allocator;

const Part = struct { id: []const u8, name: []const u8 };

const Msg = struct {
    from: u16,
    to: u16,
    text: []const u8,
    reply: bool,
};

const Seq = struct {
    a: Allocator,
    parts: std.ArrayList(Part) = .empty,
    msgs: std.ArrayList(Msg) = .empty,

    fn index(s: *Seq, id: []const u8) Allocator.Error!u16 {
        for (s.parts.items, 0..) |p, i| {
            if (std.mem.eql(u8, p.id, id)) return @intCast(i);
        }
        try s.parts.append(s.a, .{ .id = id, .name = id });
        return @intCast(s.parts.items.len - 1);
    }
};

const seq_ops = [_]struct { op: []const u8, reply: bool }{
    .{ .op = "-->>", .reply = true },
    .{ .op = "->>", .reply = false },
    .{ .op = "-->", .reply = true },
    .{ .op = "->", .reply = false },
    .{ .op = "--x", .reply = true },
    .{ .op = "-x", .reply = false },
    .{ .op = "--)", .reply = true },
    .{ .op = "-)", .reply = false },
};

/// `participant A as Alice`, or a bare `actor B`.
fn parseParticipant(s: *Seq, line: []const u8) Allocator.Error!void {
    const rest = line[std.mem.findScalar(u8, line, ' ').? + 1 ..];
    if (std.mem.find(u8, rest, " as ")) |at| {
        const id = std.mem.trim(u8, rest[0..at], " \t");
        const name = std.mem.trim(u8, rest[at + 4 ..], " \t");
        if (id.len == 0) return;
        const idx = try s.index(id);
        if (name.len > 0) s.parts.items[idx].name = name;
    } else if (rest.len > 0) {
        _ = try s.index(std.mem.trim(u8, rest, " \t"));
    }
}

/// `A->>B: text`. A line with no arrow, or no text on either side of it, is
/// ignored rather than treated as an error.
fn parseMessage(s: *Seq, line: []const u8) Allocator.Error!void {
    var at: ?usize = null;
    var op: []const u8 = "";
    var reply = false;
    var pos: usize = 0;
    while (pos < line.len and at == null) : (pos += 1) {
        for (seq_ops) |cand| {
            if (std.mem.startsWith(u8, line[pos..], cand.op)) {
                at = pos;
                op = cand.op;
                reply = cand.reply;
                break;
            }
        }
    }
    const cut = at orelse return;
    const left = std.mem.trim(u8, line[0..cut], " \t");
    var right = std.mem.trim(u8, line[cut + op.len ..], " \t");
    var text: []const u8 = "";
    if (std.mem.findScalar(u8, right, ':')) |colon| {
        text = std.mem.trim(u8, right[colon + 1 ..], " \t");
        right = std.mem.trim(u8, right[0..colon], " \t");
    }
    if (left.len == 0 or right.len == 0) return;
    try s.msgs.append(s.a, .{
        .from = try s.index(left),
        .to = try s.index(right),
        .text = text,
        .reply = reply,
    });
}

pub fn parse(a: Allocator, src: []const u8) Allocator.Error!?Seq {
    var s: Seq = .{ .a = a };
    var it = std.mem.splitScalar(u8, src, '\n');
    var first = true;
    while (it.next()) |raw| {
        var line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or std.mem.startsWith(u8, line, "%%")) continue;
        if (first) {
            first = false;
            continue;
        }
        if (std.mem.endsWith(u8, line, ";")) line = std.mem.trimEnd(u8, line, ";");
        if (std.mem.startsWith(u8, line, "participant ") or std.mem.startsWith(u8, line, "actor ")) {
            try parseParticipant(&s, line);
            continue;
        }
        if (std.mem.startsWith(u8, line, "note ") or std.mem.startsWith(u8, line, "Note ")) continue;
        try parseMessage(&s, line);
    }
    if (s.parts.items.len == 0) return null;
    if (s.parts.items.len > 64 or s.msgs.items.len > 400) return null;
    return s;
}

/// Column geometry: the head box width, the lifeline column, and the total.
const Columns = struct { bw: []usize, cx: []usize, width: usize };

/// Centring offset for a message label inside the span between two lifelines.
fn spanWidth(text: []const u8, xa: usize, xb: usize) usize {
    const span = if (xa > xb) xa - xb else xb - xa;
    const w = draw.textWidth(text);
    if (span <= w + 2) return 0;
    return (span - w) / 2;
}

fn columns(a: Allocator, s: *Seq, budget: usize, compact: bool) Allocator.Error!?Columns {
    const n = s.parts.items.len;
    const gap: usize = if (compact) 3 else 6;
    const bw = try a.alloc(usize, n);
    const cx = try a.alloc(usize, n);
    var next_left: usize = 0;
    for (s.parts.items, 0..) |p, i| {
        bw[i] = draw.textWidth(p.name) + 4;
        cx[i] = next_left + (bw[i] - 1) / 2;
        next_left += bw[i] + gap;
    }
    var width = if (n > 0) next_left - gap + 1 else 0;
    // A label keeps its text when the budget allows: widen the canvas for the
    // longest message instead of cutting it at the last lifeline.
    for (s.msgs.items) |msg| {
        const left = @min(cx[msg.from], cx[msg.to]);
        const need = left + 2 + spanWidth(msg.text, cx[msg.from], cx[msg.to]) + draw.textWidth(msg.text);
        width = @max(width, need);
    }
    if (width > budget) return null;
    return .{ .bw = bw, .cx = cx, .width = width };
}

/// A message to oneself: a short loop out of the lifeline and back.
fn selfMessage(cv: *draw.Canvas, xa: usize, y: usize, text: []const u8) void {
    cv.text(xa + 2, y, text);
    cv.bit(xa, y + 1, draw.R);
    cv.hline(y + 1, xa + 1, xa + 3);
    cv.bit(xa + 4, y + 1, draw.L | draw.D);
    cv.vline(xa + 4, y + 2, y + 2);
    cv.hline(y + 3, xa + 1, xa + 4);
    cv.bit(xa + 4, y + 3, draw.U);
    cv.put(xa + 1, y + 3, draw.arrow_left);
}

fn drawMessages(cv: *draw.Canvas, s: *Seq, cols: Columns) void {
    var y: usize = 4;
    for (s.msgs.items) |msg| {
        const xa = cols.cx[msg.from];
        const xb = cols.cx[msg.to];
        if (xa == xb) {
            selfMessage(cv, xa, y, msg.text);
            y += 4;
            continue;
        }
        const start = @min(xa, xb) + 1;
        const stop = @max(xa, xb) - 1;
        const tip = if (xb > xa) xb - 1 else xb + 1;
        if (msg.reply) {
            var x = start;
            while (x <= stop) : (x += 1) cv.put(x, y + 1, '┄');
        } else {
            cv.hline(y + 1, start, stop);
        }
        cv.put(tip, y + 1, if (xb > xa) draw.arrow_right else draw.arrow_left);
        cv.text(@min(xa, xb) + 1 + spanWidth(msg.text, xa, xb), y, msg.text);
        y += 3;
    }
}

fn drawAttempt(a: Allocator, s: *Seq, budget: usize, compact: bool) Allocator.Error!?[]const u8 {
    const cols = (try columns(a, s, budget, compact)) orelse return null;
    var height: usize = 4;
    for (s.msgs.items) |msg| height += if (msg.from == msg.to) @as(usize, 4) else 3;
    var cv = try draw.Canvas.init(a, cols.width, height);

    for (s.parts.items, 0..) |part, i| {
        const left = cols.cx[i] - (cols.bw[i] - 1) / 2;
        cv.box(.{ .x = left, .y = 0, .w = cols.bw[i] }, part.name, .rect);
    }
    for (cols.cx) |c| cv.vline(c, 3, height - 1);
    drawMessages(&cv, s, cols);
    return try cv.lines(a);
}

/// Null when the diagram does not fit even the compact spacing, so the caller
/// falls back to the source box.
pub fn render(a: Allocator, src: []const u8, budget: usize) Allocator.Error!?[]const u8 {
    var s = (try parse(a, src)) orelse return null;
    if (try drawAttempt(a, &s, budget, false)) |out| return out;
    if (try drawAttempt(a, &s, budget, true)) |out| return out;
    return null;
}

// -------------------------------------------------------------------- tests

const testing = std.testing;

fn fits(text: []const u8, budget: usize) bool {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (draw.textWidth(line) > budget) return false;
    }
    return true;
}

fn has(text: []const u8, needle: []const u8) bool {
    return std.mem.find(u8, text, needle) != null;
}

test "lifelines, a request and a reply" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const out = (try render(arena.allocator(),
        \\sequenceDiagram
        \\  User->>Daemon: pair
        \\  Daemon-->>User: cookie
        \\
    , 78)) orelse return error.NoDiagram;
    try testing.expect(has(out, "User"));
    try testing.expect(has(out, "Daemon"));
    try testing.expect(has(out, "pair"));
    try testing.expect(has(out, "cookie"));
    try testing.expect(has(out, "│"));
    try testing.expect(has(out, "▶"));
    try testing.expect(has(out, "◀"));
    try testing.expect(fits(out, 78));
}

test "a declared name, and a message to oneself" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const out = (try render(arena.allocator(),
        \\sequenceDiagram
        \\  participant A as Alice
        \\  A->>A: think
        \\  A->B: ping
        \\
    , 78)) orelse return error.NoDiagram;
    try testing.expect(has(out, "Alice"));
    try testing.expect(has(out, "B"));
    try testing.expect(has(out, "think"));
    try testing.expect(has(out, "ping"));
    try testing.expect(fits(out, 78));
}

test "a sequence too wide for the budget returns null" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const src =
        \\sequenceDiagram
        \\  a_rather_long_participant->>another_long_participant: a message that will not fit
        \\
    ;
    try testing.expect(try render(arena.allocator(), src, 30) == null);
}
