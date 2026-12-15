//! GFM tables drawn as box rows for the terminal transcript. The markdown
//! parser holds the header and the rows; this file measures and paints them.

const std = @import("std");
const Allocator = std.mem.Allocator;

const dim = "\x1b[2m";
const bold = "\x1b[1m";
const accent = "\x1b[36m";
const reset = "\x1b[0m";

/// A cell with its inline markers dropped: code spans stay visible, emphasis
/// markers do not.
pub const Cell = struct {
    text: []const u8,
    code: bool,
};

/// The first line of a table starts with `|` after indentation.
pub fn isHeader(s: []const u8) bool {
    const t = std.mem.trimStart(u8, s, " ");
    return t.len > 1 and t[0] == '|';
}

/// `|---|:--:|` — a cell may hold dashes and colons only, and one dash at least.
pub fn isSeparator(s: []const u8) bool {
    const t = std.mem.trim(u8, s, " ");
    if (t.len == 0 or t[0] != '|') return false;
    var cells_it = std.mem.splitScalar(u8, t, '|');
    var seen = false;
    while (cells_it.next()) |raw| {
        const c = std.mem.trim(u8, raw, " ");
        if (c.len == 0) continue;
        var dash = false;
        for (c) |ch| {
            if (ch == '-') {
                dash = true;
            } else if (ch != ':') return false;
        }
        if (!dash) return false;
        seen = true;
    }
    return seen;
}

/// Cells of a row, without the empty ends that the outer pipes leave.
pub fn cells(a: Allocator, line: []const u8) Allocator.Error![]Cell {
    const t = std.mem.trim(u8, line, " ");
    var out: std.ArrayList(Cell) = .empty;
    var it = std.mem.splitScalar(u8, t, '|');
    while (it.next()) |raw| {
        const at_end = (raw.ptr == t.ptr) or (raw.ptr + raw.len == t.ptr + t.len);
        if (at_end and std.mem.trim(u8, raw, " ").len == 0) continue;
        try out.append(a, parseCell(raw));
    }
    return out.items;
}

fn parseCell(raw: []const u8) Cell {
    const t = std.mem.trim(u8, raw, " ");
    if (t.len >= 2 and t[0] == '`' and t[t.len - 1] == '`') return .{ .text = t[1 .. t.len - 1], .code = true };
    return .{ .text = t, .code = false };
}

fn visible(c: Cell) usize {
    return std.unicode.utf8CountCodepoints(c.text) catch c.text.len;
}

fn byteLen(b: u8) usize {
    return std.unicode.utf8ByteSequenceLength(b) catch 1;
}

/// Cuts a cell to `w` characters, marking the loss with an ellipsis.
fn cut(a: Allocator, c: Cell, w: usize) Allocator.Error![]const u8 {
    if (visible(c) <= w) return c.text;
    if (w <= 1) return "…";
    var end: usize = 0;
    var n: usize = 0;
    while (end < c.text.len and n < w - 1) {
        end += byteLen(c.text[end]);
        n += 1;
    }
    return std.fmt.allocPrint(a, "{s}…", .{c.text[0..end]});
}

fn pad(a: Allocator, text: []const u8, w: usize) Allocator.Error![]const u8 {
    const have = std.unicode.utf8CountCodepoints(text) catch text.len;
    if (have >= w) return text;
    const fill = try a.alloc(u8, w - have);
    @memset(fill, ' ');
    return std.mem.concat(a, u8, &.{ text, fill });
}

/// Paints the header, a rule and the body rows. `width` is the terminal
/// budget; a table wider than that shrinks its columns evenly.
pub fn render(a: Allocator, head: []const u8, rows: []const []const u8, width: usize) Allocator.Error![]const u8 {
    const head_cells = try cells(a, head);
    const cols = head_cells.len;
    if (cols == 0) return "";
    const parsed = try a.alloc([]Cell, rows.len);
    for (rows, 0..) |row, i| parsed[i] = try cells(a, row);

    const widths = try a.alloc(usize, cols);
    @memset(widths, 0);
    for (head_cells, 0..) |c, i| widths[i] = @max(widths[i], visible(c));
    for (parsed) |row| {
        for (row, 0..) |c, i| {
            if (i < cols) widths[i] = @max(widths[i], visible(c));
        }
    }
    for (widths) |*w| w.* = @min(w.*, 48);
    const budget = if (width == 0) 80 else width;
    var total: usize = 1;
    for (widths) |w| total += w + 3;
    if (total > budget) {
        const room = if (budget > cols * 4 + 1) (budget - cols - 1) / cols else 4;
        for (widths) |*w| w.* = @min(w.*, @max(room, 4));
    }

    var out: std.ArrayList(u8) = .empty;
    try appendRow(a, &out, head_cells, widths, true);
    try appendRule(a, &out, widths);
    for (parsed) |r| try appendRow(a, &out, r, widths, false);
    return out.items;
}

fn appendRow(a: Allocator, out: *std.ArrayList(u8), cs: []const Cell, widths: []const usize, header: bool) Allocator.Error!void {
    try out.appendSlice(a, dim ++ "│" ++ reset);
    for (widths, 0..) |w, i| {
        const c: Cell = if (i < cs.len) cs[i] else .{ .text = "", .code = false };
        const shown = try pad(a, try cut(a, c, w), w);
        try out.appendSlice(a, " ");
        if (header) try out.appendSlice(a, bold);
        if (c.code) try out.appendSlice(a, accent);
        try out.appendSlice(a, shown);
        try out.appendSlice(a, reset ++ dim ++ "│" ++ reset);
    }
    try out.appendSlice(a, "\n");
}

fn appendRule(a: Allocator, out: *std.ArrayList(u8), widths: []const usize) Allocator.Error!void {
    try out.appendSlice(a, dim ++ "├");
    for (widths) |w| {
        var i: usize = 0;
        while (i < w + 2) : (i += 1) try out.appendSlice(a, "─");
        try out.appendSlice(a, "┼");
    }
    try out.appendSlice(a, "\n" ++ reset);
}

test "a separator is recognised and a body row is not" {
    try std.testing.expect(isSeparator(" | --- | --- |"));
    try std.testing.expect(isSeparator("|---|:--:|"));
    try std.testing.expect(!isSeparator("| a | b |"));
    try std.testing.expect(isHeader("  | a | b |"));
}

test "a table paints each cell and the rule" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const out = try render(arena.allocator(), "| a | b |", &.{"| 1 | 2 |"}, 80);
    try std.testing.expect(std.mem.find(u8, out, "a") != null);
    try std.testing.expect(std.mem.find(u8, out, "├") != null);
    try std.testing.expect(std.mem.find(u8, out, "2") != null);
}
