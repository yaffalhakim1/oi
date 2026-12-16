//! Queued prompts: the composer foot, and the list a key opens to review,
//! steer or take back a prompt that waits for the running turn.
//!
//! The rows live in the durable inbox (inbox.zig), so a prompt queued by the
//! terminal UI survives a restart and is the same queue the daemon and the web
//! client use. This file holds no state beyond the selection: it reads rows,
//! renders them, and maps keys to an action.

const std = @import("std");
const Allocator = std.mem.Allocator;
const oi = @import("oi");
const json = oi.json;
const inbox = oi.inbox;
const sqlite = oi.sqlite;
const scr = @import("screen.zig");
const term = @import("term.zig");

/// One pending prompt: its inbox row id and the text it will send.
pub const Item = struct {
    id: []const u8,
    text: []const u8,
};

/// What a key in the list asked for.
pub const Action = enum { none, steer, remove, edit, close };

/// Rows shown at once; the rest scroll with the selection.
pub const rows = 6;

pub const List = struct {
    open: bool = false,
    sel: usize = 0,
    /// First visible row.
    top: usize = 0,

    /// Keeps the selection and the scroll inside `count` rows.
    pub fn clamp(l: *List, count: usize) void {
        if (count == 0) {
            l.sel = 0;
            l.top = 0;
            return;
        }
        if (l.sel >= count) l.sel = count - 1;
        if (l.sel < l.top) l.top = l.sel;
        if (l.sel >= l.top + rows) l.top = l.sel + 1 - rows;
        if (l.top + rows > count) l.top = count -| rows;
    }

    /// Maps one key to an action and moves the selection.
    pub fn key(l: *List, k: term.Key, count: usize) Action {
        var action: Action = .none;
        switch (k) {
            .up, .ctrl_p => if (l.sel > 0) {
                l.sel -= 1;
            },
            .down => if (l.sel + 1 < count) {
                l.sel += 1;
            },
            .home => l.sel = 0,
            .end => l.sel = count -| 1,
            .enter => if (count > 0) {
                action = .steer;
            },
            .delete, .ctrl_k => if (count > 0) {
                action = .remove;
            },
            .esc, .ctrl_c, .ctrl_d => action = .close,
            .rune => |r| switch (r) {
                'j' => if (l.sel + 1 < count) {
                    l.sel += 1;
                },
                'k' => if (l.sel > 0) {
                    l.sel -= 1;
                },
                'e', 'E' => if (count > 0) {
                    action = .edit;
                },
                'd', 'D', 'x', 'X' => if (count > 0) {
                    action = .remove;
                },
                'q', 'Q' => action = .close,
                else => {},
            },
            else => {},
        }
        l.clamp(count);
        return action;
    }

    /// The row the next action applies to.
    pub fn selected(l: *const List, count: usize) ?usize {
        return if (l.sel < count) l.sel else null;
    }
};

/// Reads the session's queued prompts, oldest first. Strings live in `a`.
pub fn load(db: sqlite.Db, a: Allocator, sid: []const u8) []Item {
    if (sid.len == 0) return &.{};
    const found = inbox.list(db, a, sid) catch return &.{};
    var out: std.ArrayList(Item) = .empty;
    for (found) |r| {
        if (!std.mem.eql(u8, r.delivery, "queue")) continue;
        const v = json.parseOrNull(a, r.body) orelse continue;
        const text = json.str(v, "text");
        if (text.len == 0 and json.get(v, "blocks") == null) continue;
        out.append(a, .{ .id = r.id, .text = text }) catch return &.{};
    }
    return out.toOwnedSlice(a) catch &.{};
}

/// The composer foot: how many prompts wait, and the key that shows them.
pub fn foot(a: Allocator, items: []const Item) []const u8 {
    if (items.len == 0) return "";
    return std.fmt.allocPrint(a, "{d} queued · ctrl+q", .{items.len}) catch "queued";
}

/// Height of the review box, including its border.
pub fn height(count: usize) i32 {
    return @intCast(@min(count, rows) + 2);
}

/// Draws the review box. `y` is its top row; the composer sits below it.
pub fn draw(l: *const List, items: []const Item, b: *scr.Buf, y: i32, a: Allocator) void {
    const n = @min(items.len, rows);
    if (n == 0) return;
    const hh = height(items.len);
    const page = if (items.len > rows)
        std.fmt.allocPrint(a, "{d}–{d} of {d}", .{ l.top + 1, l.top + n, items.len }) catch ""
    else
        "";
    const title = std.fmt.allocPrint(a, "Queued prompts · {d}", .{items.len}) catch "Queued prompts";
    b.box(0, y, b.w, hh, .{ .fg = scr.border }, .{
        .title = title,
        .title_st = .{ .fg = scr.cyan, .attrs = .{ .bold = true } },
        .foot = page,
    });
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const idx = l.top + i;
        const it = items[idx];
        const ry = y + 1 + @as(i32, @intCast(i));
        const is_sel = idx == l.sel;
        const bg: u32 = if (is_sel) scr.sel_bg else 0;
        if (is_sel) b.fill(1, ry, b.w - 2, 1, .{ .bg = bg });
        _ = b.text(2, ry, if (is_sel) "›" else " ", .{ .fg = scr.cyan, .bg = bg, .attrs = .{ .bold = true } });
        const line = preview(a, it.text, b.w - 6);
        _ = b.textW(4, ry, line, .{ .fg = if (is_sel) scr.cyan else 0, .bg = bg, .attrs = .{ .bold = is_sel } }, b.w - 6);
    }
}

/// One line for the list: newlines folded, the width trimmed with an ellipsis.
fn preview(a: Allocator, text: []const u8, width: i32) []const u8 {
    var line: std.ArrayList(u8) = .empty;
    for (text) |c| line.append(a, if (c == '\n' or c == '\t' or c == '\r') ' ' else c) catch return "";
    const flat = std.mem.trim(u8, line.items, " ");
    if (width <= 1) return "";
    if (scr.strWidth(flat) <= width) return flat;
    return scr.fit(a, flat, width);
}

test "the list keeps its selection and scroll inside the rows it has" {
    var l: List = .{};
    l.clamp(0);
    try std.testing.expectEqual(@as(usize, 0), l.sel);

    l.sel = 9;
    l.clamp(4);
    try std.testing.expectEqual(@as(usize, 3), l.sel);

    // a selection below the window scrolls the window down to it
    l.sel = 9;
    l.clamp(20);
    try std.testing.expectEqual(@as(usize, 4), l.top);
    try std.testing.expectEqual(@as(usize, 9), l.sel);

    // a selection above the window scrolls it back up
    l.sel = 1;
    l.clamp(20);
    try std.testing.expectEqual(@as(usize, 1), l.top);

    // the last page fills the window instead of leaving a gap
    l.sel = 19;
    l.clamp(20);
    try std.testing.expectEqual(@as(usize, 14), l.top);
}

test "keys map to actions and move the selection" {
    var l: List = .{};
    try std.testing.expectEqual(Action.steer, l.key(.enter, 3));
    try std.testing.expectEqual(Action.none, l.key(.enter, 0));
    try std.testing.expectEqual(Action.remove, l.key(.delete, 3));
    try std.testing.expectEqual(Action.remove, l.key(.{ .rune = 'd' }, 3));
    try std.testing.expectEqual(Action.edit, l.key(.{ .rune = 'e' }, 3));
    try std.testing.expectEqual(Action.close, l.key(.esc, 3));
    try std.testing.expectEqual(Action.close, l.key(.{ .rune = 'q' }, 3));

    _ = l.key(.down, 3);
    try std.testing.expectEqual(@as(usize, 1), l.sel);
    _ = l.key(.{ .rune = 'j' }, 3);
    try std.testing.expectEqual(@as(usize, 2), l.sel);
    _ = l.key(.down, 3);
    try std.testing.expectEqual(@as(usize, 2), l.sel);
    _ = l.key(.up, 3);
    try std.testing.expectEqual(@as(usize, 1), l.sel);
    try std.testing.expectEqual(@as(?usize, 1), l.selected(3));
    try std.testing.expectEqual(@as(?usize, null), l.selected(0));
}
