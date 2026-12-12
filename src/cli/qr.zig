//! Terminal QR Codes for `oi pair`, over third_party/qrcodegen (MIT).
//!
//! `oi_qr.c` draws the matrix with half blocks, two module rows per text row.
//! Dark modules stay the terminal background and light modules draw blocks, so
//! the code reads on a dark terminal.

const std = @import("std");
const Allocator = std.mem.Allocator;

extern fn oi_qr_unicode(text: [*:0]const u8, border: c_int, out: [*]u8, max: usize) usize;

pub const Error = error{ OutOfMemory, TooLong };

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
