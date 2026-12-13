//! The paint layer for text diagrams: a cell canvas, box drawing and the small
//! amount of text measurement the layouts need.
//!
//! A cell carries direction bits rather than a glyph, so the glyph is chosen at
//! the end from the pieces that meet there. Two edges that cross then print a
//! junction instead of one overwriting the other.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Direction bits for one cell.
pub const L: u8 = 1;
pub const R: u8 = 2;
pub const U: u8 = 4;
pub const D: u8 = 8;

pub const arrow_down: u32 = '▼';
pub const arrow_up: u32 = '▲';
pub const arrow_left: u32 = '◀';
pub const arrow_right: u32 = '▶';

pub const Shape = enum { rect, round, diamond };

/// Widest label a node may carry; longer labels are cut when drawn.
pub const max_label = 32;

/// A node box. Height is always three rows, so only the top-left corner and the
/// width are stored.
pub const Box = struct { x: usize, y: usize, w: usize };

// --------------------------------------------------------------------- text

fn runeLen(s: []const u8, i: usize) usize {
    const b = s[i];
    if (b < 0x80) return 1;
    if (b & 0xE0 == 0xC0) return @min(2, s.len - i);
    if (b & 0xF0 == 0xE0) return @min(3, s.len - i);
    if (b & 0xF8 == 0xF0) return @min(4, s.len - i);
    return 1;
}

fn runeAt(s: []const u8, i: *usize) u32 {
    const n = runeLen(s, i.*);
    const b = s[i.*];
    i.* += n;
    if (n == 1) return b;
    var cp: u32 = switch (n) {
        2 => b & 0x1F,
        3 => b & 0x0F,
        else => b & 0x07,
    };
    var k: usize = 1;
    while (k < n) : (k += 1) cp = (cp << 6) | (s[i.* - n + k] & 0x3F);
    return cp;
}

/// Every rune counts as one column. Wide glyphs (CJK, emoji) are drawn one
/// column wide, so a label may look tight but the budget still holds.
pub fn textWidth(s: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) i += runeLen(s, i);
    return n;
}

pub fn appendRune(out: *std.ArrayList(u8), a: Allocator, cp: u32) Allocator.Error!void {
    if (cp < 0x80) {
        try out.append(a, @intCast(cp));
    } else if (cp < 0x800) {
        try out.append(a, @intCast(0xC0 | (cp >> 6)));
        try out.append(a, @intCast(0x80 | (cp & 0x3F)));
    } else if (cp < 0x10000) {
        try out.append(a, @intCast(0xE0 | (cp >> 12)));
        try out.append(a, @intCast(0x80 | ((cp >> 6) & 0x3F)));
        try out.append(a, @intCast(0x80 | (cp & 0x3F)));
    } else {
        try out.append(a, @intCast(0xF0 | (cp >> 18)));
        try out.append(a, @intCast(0x80 | ((cp >> 12) & 0x3F)));
        try out.append(a, @intCast(0x80 | ((cp >> 6) & 0x3F)));
        try out.append(a, @intCast(0x80 | (cp & 0x3F)));
    }
}

pub fn appendClipped(out: *std.ArrayList(u8), a: Allocator, s: []const u8, limit: usize) Allocator.Error!void {
    var i: usize = 0;
    var col: usize = 0;
    while (i < s.len and col < limit) : (col += 1) {
        try appendRune(out, a, runeAt(s, &i));
    }
}

// ------------------------------------------------------------------- canvas

pub const Canvas = struct {
    w: usize,
    h: usize,
    dirs: []u8,
    lit: []u32,

    pub fn init(a: Allocator, w: usize, h: usize) Allocator.Error!Canvas {
        const n = @max(w * h, 1);
        const cv: Canvas = .{
            .w = w,
            .h = h,
            .dirs = try a.alloc(u8, n),
            .lit = try a.alloc(u32, n),
        };
        @memset(cv.dirs, 0);
        @memset(cv.lit, 0);
        return cv;
    }

    fn at(cv: *const Canvas, x: usize, y: usize) ?usize {
        if (x >= cv.w or y >= cv.h) return null;
        return y * cv.w + x;
    }

    pub fn bit(cv: *Canvas, x: usize, y: usize, b: u8) void {
        if (cv.at(x, y)) |i| cv.dirs[i] |= b;
    }

    pub fn put(cv: *Canvas, x: usize, y: usize, cp: u32) void {
        if (cv.at(x, y)) |i| {
            cv.lit[i] = cp;
            cv.dirs[i] = 0;
        }
    }

    pub fn text(cv: *Canvas, x: usize, y: usize, s: []const u8) void {
        var i: usize = 0;
        var col = x;
        while (i < s.len and col < cv.w) {
            const cp = runeAt(s, &i);
            cv.put(col, y, cp);
            col += 1;
        }
    }

    fn textClipped(cv: *Canvas, x: usize, y: usize, s: []const u8, cols: usize) void {
        var i: usize = 0;
        var col: usize = 0;
        var cell = x;
        while (i < s.len and col < cols and cell < cv.w) : (col += 1) {
            cv.put(cell, y, runeAt(s, &i));
            cell += 1;
        }
    }

    pub fn hline(cv: *Canvas, y: usize, xa: usize, xb: usize) void {
        const x0 = @min(xa, xb);
        const x1 = @max(xa, xb);
        if (x0 == x1) {
            cv.bit(x0, y, L | R);
            return;
        }
        cv.bit(x0, y, R);
        var x = x0 + 1;
        while (x < x1) : (x += 1) cv.bit(x, y, L | R);
        cv.bit(x1, y, L);
    }

    pub fn vline(cv: *Canvas, x: usize, ya: usize, yb: usize) void {
        const y0 = @min(ya, yb);
        const y1 = @max(ya, yb);
        if (y0 == y1) {
            cv.bit(x, y0, U | D);
            return;
        }
        cv.bit(x, y0, D);
        var y = y0 + 1;
        while (y < y1) : (y += 1) cv.bit(x, y, U | D);
        cv.bit(x, y1, U);
    }

    pub fn box(cv: *Canvas, b: Box, label: []const u8, shape: Shape) void {
        // A box narrower than this has no room for a label or its corners.
        if (b.w < 4) return;
        const tl: u32 = switch (shape) {
            .rect => '┌',
            .round => '╭',
            .diamond => '╱',
        };
        const tr: u32 = switch (shape) {
            .rect => '┐',
            .round => '╮',
            .diamond => '╲',
        };
        const bl: u32 = switch (shape) {
            .rect => '└',
            .round => '╰',
            .diamond => '╲',
        };
        const br: u32 = switch (shape) {
            .rect => '┘',
            .round => '╯',
            .diamond => '╱',
        };
        cv.put(b.x, b.y, tl);
        cv.put(b.x + b.w - 1, b.y, tr);
        for (1..b.w - 1) |i| cv.put(b.x + i, b.y, '─');
        cv.put(b.x, b.y + 1, '│');
        cv.put(b.x + b.w - 1, b.y + 1, '│');
        cv.textClipped(b.x + 2, b.y + 1, label, b.w - 4);
        cv.put(b.x, b.y + 2, bl);
        cv.put(b.x + b.w - 1, b.y + 2, br);
        for (1..b.w - 1) |i| cv.put(b.x + i, b.y + 2, '─');
    }

    pub fn lines(cv: *const Canvas, a: Allocator) Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        var y: usize = 0;
        while (y < cv.h) : (y += 1) {
            var last: usize = cv.w;
            while (last > 0) : (last -= 1) {
                const i = y * cv.w + last - 1;
                if (cv.lit[i] != 0 or cv.dirs[i] != 0) break;
            }
            var x: usize = 0;
            while (x < last) : (x += 1) {
                const i = y * cv.w + x;
                const cp: u32 = if (cv.lit[i] != 0) cv.lit[i] else glyphOf(cv.dirs[i]);
                try appendRune(&out, a, cp);
            }
            if (y + 1 < cv.h) try out.append(a, '\n');
        }
        while (out.items.len > 0 and out.items[out.items.len - 1] == '\n') _ = out.pop();
        return out.items;
    }
};

fn glyphOf(mask: u8) u32 {
    return switch (mask) {
        0 => ' ',
        1, 2, 3 => '─',
        4, 8, 12 => '│',
        5 => '┘',
        6 => '└',
        9 => '┐',
        10 => '┌',
        7 => '┴',
        11 => '┬',
        13 => '┤',
        14 => '├',
        15 => '┼',
        else => ' ',
    };
}

// -------------------------------------------------------------------- tests

const testing = std.testing;

test "a box keeps its label inside the border" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cv = try Canvas.init(a, 12, 3);
    cv.box(.{ .x = 0, .y = 0, .w = 9 }, "Label too long", .rect);
    const out = try cv.lines(a);
    try testing.expect(std.mem.find(u8, out, "┌") != null);
    try testing.expect(std.mem.find(u8, out, "┐") != null);
    try testing.expect(std.mem.find(u8, out, "Label") != null);
    try testing.expect(std.mem.find(u8, out, "too") == null);
}

test "crossing lines become a junction" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cv = try Canvas.init(a, 5, 3);
    cv.hline(1, 0, 4);
    cv.vline(2, 0, 2);
    const out = try cv.lines(a);
    try testing.expect(std.mem.find(u8, out, "┼") != null);
}

test "text is measured and clipped per rune" {
    try testing.expectEqual(@as(usize, 3), textWidth("abc"));
    try testing.expectEqual(@as(usize, 3), textWidth("aé€"));
    try testing.expectEqual(@as(usize, 3), textWidth("日本語"));
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    try appendClipped(&out, testing.allocator, "abcdef", 3);
    try testing.expectEqualStrings("abc", out.items);
}
