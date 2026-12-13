//! Terminal QR Codes for `oi pair`, over third_party/qrcodegen (MIT).
//!
//! `oi_qr.c` draws the matrix with half blocks, two module rows per text row.
//! Dark modules stay the terminal background and light modules draw blocks, so
//! the code reads on a dark terminal.

const std = @import("std");
const Allocator = std.mem.Allocator;

extern fn oi_qr_unicode(text: [*:0]const u8, border: c_int, out: [*]u8, max: usize) usize;

pub const Error = error{ OutOfMemory, TooLong };

/// Resets every SGR attribute. Dark modules rely on the terminal's default
/// background, so a style left over from earlier output would colour the code.
pub const reset = "\x1b[0m";

/// `text` as QR Code rows (each ends with "\n"), with `border` modules of quiet
/// zone. The caller frees the result.
pub fn unicode(a: Allocator, text: []const u8, border: c_int) Error![]u8 {
    const z = try a.allocSentinel(u8, text.len, 0);
    @memcpy(z, text);
    defer a.free(z);
    // Ask for the size without writing, then render into exactly that space.
    var probe: [1]u8 = undefined;
    const need = oi_qr_unicode(z.ptr, border, &probe, 0);
    if (need == 0) return error.TooLong;
    const out = try a.alloc(u8, need + 1);
    out[0] = 0;
    const got = oi_qr_unicode(z.ptr, border, out.ptr, out.len);
    if (got != need) {
        a.free(out);
        return error.TooLong;
    }
    return out[0..need];
}

/// The art as one printable block: `indent` before every row, and a "\n" after
/// every row. With `styled`, the block starts and ends with `reset`, so a style
/// from earlier output cannot colour the blocks and nothing is left active.
///
/// One call writes the image and its resets together. A row at a time leaves
/// the drawing open to anything else that writes to the same terminal, which is
/// how stray text such as `[41;5m` can appear after the code.
pub fn printable(a: Allocator, text: []const u8, border: c_int, indent: []const u8, styled: bool) Error![]u8 {
    const art = try unicode(a, text, border);
    defer a.free(art);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    if (styled) try out.appendSlice(a, reset);
    var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, art, "\n"), '\n');
    while (it.next()) |row| {
        try out.appendSlice(a, indent);
        try out.appendSlice(a, row);
        try out.append(a, '\n');
    }
    if (styled) try out.appendSlice(a, reset);
    return out.items;
}

test "a short payload renders rows of blocks" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const qr = try unicode(a, "{\"code\":\"abc\",\"urls\":[\"https://x.y\"]}", 2);
    try std.testing.expect(std.mem.find(u8, qr, "\xE2\x96\x88") != null);
    // Every row has the same number of glyphs (bytes differ: a block is three
    // bytes, a space is one).
    var it = std.mem.splitScalar(u8, qr, '\n');
    const first = it.next().?;
    const cols = std.unicode.utf8CountCodepoints(first) catch unreachable;
    while (it.next()) |row| {
        if (row.len == 0) break;
        try std.testing.expectEqual(cols, std.unicode.utf8CountCodepoints(row) catch 0);
    }
}

const test_payload = "{\"code\":\"sgVkqyn356kDMfiW8JDJyQ\",\"urls\":[\"https://abc.opentunnel.xyz\"],\"name\":\"DESKTOP-ABCDEFG\"}";

/// Fails on any byte that is not printable UTF-8 text or a well-formed
/// `ESC [ digits and semicolons m` sequence.
fn expectTextAndWellFormedSgr(s: []const u8) !void {
    try std.testing.expect(std.unicode.utf8ValidateSlice(s));
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] != 0x1b) {
            try std.testing.expect(s[i] == '\n' or (s[i] >= 0x20 and s[i] != 0x7f));
            i += 1;
            continue;
        }
        try std.testing.expect(i + 2 < s.len);
        try std.testing.expectEqual(@as(u8, '['), s[i + 1]);
        var j = i + 2;
        while (j < s.len and s[j] != 'm') : (j += 1) {
            const c = s[j];
            try std.testing.expect((c >= '0' and c <= '9') or c == ';');
        }
        try std.testing.expect(j < s.len);
        i = j + 1;
    }
}

test "a printed QR is blocks, spaces and newlines only" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const block = try printable(a, test_payload, 2, "  ", false);
    try std.testing.expect(std.mem.findScalar(u8, block, 0x1b) == null);
    var view = try std.unicode.Utf8View.init(block);
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        try std.testing.expect(cp == '\n' or cp == ' ' or cp == 0x2588 or cp == 0x2580 or cp == 0x2584);
    }
    // Every row is indented, and the block ends with one newline: no control
    // text and no blank tail after the image.
    var lines = std.mem.splitScalar(u8, block, '\n');
    var rows: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        try std.testing.expect(std.mem.startsWith(u8, line, "  "));
        rows += 1;
    }
    try std.testing.expect(rows > 10);
    try std.testing.expect(std.mem.endsWith(u8, block, "\n"));
    try std.testing.expect(!std.mem.endsWith(u8, block, "\n\n"));
}

test "a styled QR block carries only well-formed SGR resets" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const block = try printable(a, test_payload, 2, "  ", true);
    try expectTextAndWellFormedSgr(block);
    try std.testing.expect(std.mem.startsWith(u8, block, reset));
    try std.testing.expect(std.mem.endsWith(u8, block, reset));
    // Only the two resets; nothing is left active and nothing follows the image
    // except the newline that ends its last row.
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, block, "\x1b"));
    try std.testing.expect(std.mem.endsWith(u8, block[reset.len .. block.len - reset.len], "\n"));
}
