//! A thinking block in the transcript: one line while closed, the text while
//! open. The line says only that the model is thinking: the count and the key
//! hint cost attention on every row without helping the reader.

const std = @import("std");
const oi = @import("oi");
const Allocator = std.mem.Allocator;
const util = oi.util;

const style = "\x1b[2;3m";
const reset = "\x1b[0m";

/// `thinking`. The mark says whether the block is open: `+` closed, `-` open.
/// The spinner takes its place while tokens arrive, so a running block never
/// looks finished while the model reasons.
pub fn line(a: Allocator, running: bool, expanded: bool, spinner: []const u8) []const u8 {
    const mark = if (running) spinner else if (expanded) "-" else "+";
    return std.fmt.allocPrint(a, style ++ "{s} thinking" ++ reset, .{mark}) catch "";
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

test "a closed block is one quiet line" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqual(@as(usize, 3), lines("first\nsecond\nthird"));
    try std.testing.expectEqual(@as(usize, 1), lines("one\n"));
    try std.testing.expectEqual(@as(usize, 0), lines(" \n "));
    try std.testing.expectEqualStrings("\x1b[2;3m+ thinking\x1b[0m", line(a, false, false, ""));
    try std.testing.expectEqualStrings("\x1b[2;3m- thinking\x1b[0m", line(a, false, true, ""));
}

test "a running block shows the spinner in place of the mark" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("\x1b[2;3m⠹ thinking\x1b[0m", line(arena.allocator(), true, false, "⠹"));
}
