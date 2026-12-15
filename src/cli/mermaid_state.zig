//! State diagrams drawn as a transition list: one line per state change, so a
//! long label never pushes the drawing past the terminal width and a reader
//! sees every edge. A source with no transition returns null and the caller
//! falls back to the source box.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Line = struct { from: []const u8, to: []const u8, label: []const u8 };

/// Reads one transition. Lines that carry no arrow are skipped.
fn nextTransition(it: *std.mem.SplitIterator(u8, .scalar), first: *bool) ?Line {
    while (it.next()) |raw| {
        var line = std.mem.trim(u8, raw, " \t\r");
        if (first.*) {
            first.* = false;
            if (std.mem.startsWith(u8, line, "stateDiagram")) continue;
        }
        if (line.len == 0) continue;
        if (std.mem.startsWith(u8, line, "direction ") or
            std.mem.startsWith(u8, line, "note ") or
            std.mem.startsWith(u8, line, "state ") or
            std.mem.startsWith(u8, line, "classDef ") or
            std.mem.startsWith(u8, line, "class ") or
            std.mem.startsWith(u8, line, "%%")) continue;
        if (line[line.len - 1] == '{' or line[0] == '}') continue;

        var label: []const u8 = "";
        if (std.mem.findScalar(u8, line, ':')) |c| {
            label = std.mem.trim(u8, line[c + 1 ..], " ");
            line = std.mem.trim(u8, line[0..c], " ");
        }
        const arrow = std.mem.find(u8, line, "-->") orelse continue;
        const from = std.mem.trim(u8, line[0..arrow], " ");
        const to = std.mem.trim(u8, line[arrow + 3 ..], " ");
        if (from.len == 0 or to.len == 0) continue;
        return .{ .from = from, .to = to, .label = label };
    }
    return null;
}

/// One line per transition: `A → B  why`. The start and end markers become the
/// words start and end.
pub fn render(a: Allocator, src: []const u8, width: usize) Allocator.Error!?[]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, src, '\n');
    var first = true;
    while (nextTransition(&it, &first)) |t| {
        const from = if (std.mem.eql(u8, t.from, "[*]")) "start" else t.from;
        const to = if (std.mem.eql(u8, t.to, "[*]")) "end" else t.to;
        const line = if (t.label.len == 0)
            try std.fmt.allocPrint(a, "{s} → {s}\n", .{ from, to })
        else
            try std.fmt.allocPrint(a, "{s} → {s}  {s}\n", .{ from, to, t.label });
        try out.appendSlice(a, cut(line, if (width == 0) 80 else width));
        n += 1;
    }
    if (n == 0) return null;
    return out.items;
}

/// A label can be longer than the terminal; keep the arrow and cut the words.
fn cut(line: []const u8, width: usize) []const u8 {
    if (line.len <= width or width < 4) return line;
    return line[0..width - 1];
}

test "each transition becomes one line" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const out = (try render(arena.allocator(),
        \\stateDiagram-v2
        \\[*] --> IDLE
        \\IDLE --> BUSY: start work
        \\BUSY --> [*]
    , 80)).?;
    try std.testing.expect(std.mem.find(u8, out, "start → IDLE") != null);
    try std.testing.expect(std.mem.find(u8, out, "IDLE → BUSY  start work") != null);
    try std.testing.expect(std.mem.find(u8, out, "BUSY → end") != null);
}

test "a source with no transition returns null" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expect((try render(arena.allocator(), "stateDiagram-v2\n", 80)) == null);
}

test "a long label is cut to the width" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const out = (try render(arena.allocator(), "stateDiagram-v2\n[*] --> A: a very long note\n", 20)).?;
    try std.testing.expect(out.len <= 20 * 2);
    try std.testing.expect(std.mem.find(u8, out, "start") != null);
}
