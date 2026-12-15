//! A thinking block in the transcript: one line while closed, the text while
//! open. The closed line says how much text is inside, so the reader can
//! decide whether to open it without paying for the text.

const std = @import("std");
const oi = @import("oi");
const scr = @import("screen.zig");

const Allocator = std.mem.Allocator;
const util = oi.util;

const style = "\x1b[2;3m";
const reset = "\x1b[0m";

/// `+ thinking · 42 lines · ctrl+t`. The mark says whether the block is open:
/// `+` closed, `-` open. The spinner takes its place while tokens arrive, so a
/// running block never looks finished while the model reasons.
pub fn line(a: Allocator, text: []const u8, running: bool, expanded: bool, spinner: []const u8, width: i32) []const u8 {
    const mark = if (running) spinner else if (expanded) "-" else "+";
    const n = lines(text);
    const full = if (n == 0)
        std.fmt.allocPrint(a, "{s} thinking · ctrl+t", .{mark}) catch return ""
    else
        std.fmt.allocPrint(a, "{s} thinking · {d} {s} · ctrl+t", .{ mark, n, if (n == 1) "line" else "lines" }) catch return "";
    // A narrow terminal cuts the line instead of wrapping it: a closed block
    // must cost exactly one row.
    const shown = if (scr.strWidth(full) <= width) full else scr.fit(a, full, width);
    return std.fmt.allocPrint(a, style ++ "{s}" ++ reset, .{shown}) catch "";
}

/// The text, indented under its line. Empty text draws nothing: a block with
/// no words would only repeat its own line.
pub fn body(a: Allocator, text: []const u8) []const u8 {
    const trimmed = util.trimSpace(text);
    if (trimmed.len == 0) return "";
    const indented = util.replaceAll(a, trimmed, "\n", "\n  ") catch trimmed;
    return std.fmt.allocPrint(a, style ++ "  {s}" ++ reset, .{indented}) catch "";
}

/// Non-empty lines, ignoring trailing whitespace.
pub fn lines(text: []const u8) usize {
    const trimmed = std.mem.trimEnd(u8, util.trimSpace(text), " \t\r\n");
    if (trimmed.len == 0) return 0;
    return std.mem.countScalar(u8, trimmed, '\n') + 1;
}

test "a closed block is one line that counts the text" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqual(@as(usize, 3), lines("first\nsecond\nthird"));
    try std.testing.expectEqual(@as(usize, 1), lines("one\n"));
    try std.testing.expectEqual(@as(usize, 0), lines(" \n "));
    try std.testing.expectEqualStrings("\x1b[2;3m+ thinking · 3 lines · ctrl+t\x1b[0m", line(a, "first\nsecond\nthird", false, false, "", 80));
}

test "a running block shows the spinner and one line keeps its noun" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("\x1b[2;3m⠹ thinking · 1 line · ctrl+t\x1b[0m", line(arena.allocator(), "one", true, false, "⠹", 80));
}

test "a narrow line is cut to the width and stays one line" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const l = line(a, "a\nb", false, false, "", 20);
    var rows: std.ArrayList([]scr.Cell) = .empty;
    try scr.layoutAnsi(a, &rows, l, 20, 2, .{});
    try std.testing.expectEqual(@as(usize, 1), rows.items.len);
}

test "the body is indented under the line" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("\x1b[2;3m  one\n  two\x1b[0m", body(arena.allocator(), "one\ntwo"));
}
