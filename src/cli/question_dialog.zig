//! The `question` tool's dialog for the full-screen UI: the header and the
//! question, its options with descriptions, a free-form answer that is always
//! available, and several questions asked in order. It owns copies of the
//! kernel's borrowed strings, because a dialog can wait in a queue while other
//! approvals come and go.

const std = @import("std");
const oi = @import("oi");
const scr = @import("screen.zig");
const term = @import("term.zig");

const Allocator = std.mem.Allocator;
const Key = term.Key;

pub const Outcome = enum { idle, answered, dismissed };

const Question = oi.Kernel.Question;

pub const Dialog = struct {
    gpa: Allocator,
    id: u32,
    arena: std.heap.ArenaAllocator,
    questions: []const Question,
    /// The question on screen.
    at: usize = 0,
    /// The highlighted option of the current question.
    cursor: usize = 0,
    /// Toggled options (only meaningful when the question allows several).
    picks: []bool = &.{},
    /// The free-form answer being typed.
    free: std.ArrayList(u8) = .empty,
    /// Finished answers, one gpa-owned string list per question.
    answers: std.ArrayList([]const []const u8) = .empty,

    pub fn init(gpa: Allocator, id: u32, questions: []const oi.Kernel.Question) Allocator.Error!*Dialog {
        const d = try gpa.create(Dialog);
        d.* = .{ .gpa = gpa, .id = id, .arena = .init(gpa), .questions = &.{} };
        errdefer {
            d.arena.deinit();
            gpa.destroy(d);
        }
        const a = d.arena.allocator();
        const list = try a.alloc(Question, questions.len);
        for (questions, 0..) |q, i| {
            const opts = try a.alloc(oi.Kernel.QuestionOption, q.options.len);
            for (q.options, 0..) |o, j| opts[j] = .{
                .label = try a.dupe(u8, o.label),
                .description = try a.dupe(u8, o.description),
            };
            list[i] = .{
                .header = try a.dupe(u8, q.header),
                .question = try a.dupe(u8, q.question),
                .options = opts,
                .multiple = q.multiple,
            };
        }
        d.questions = list;
        try d.select(0);
        return d;
    }

    pub fn deinit(d: *Dialog) void {
        for (d.answers.items) |ans| {
            for (ans) |s| d.gpa.free(s);
            d.gpa.free(ans);
        }
        d.answers.deinit(d.gpa);
        d.free.deinit(d.gpa);
        if (d.picks.len > 0) d.gpa.free(d.picks);
        d.arena.deinit();
        d.gpa.destroy(d);
    }

    /// Moves to question `i` and clears the answer controls under it.
    fn select(d: *Dialog, i: usize) Allocator.Error!void {
        d.at = i;
        d.cursor = 0;
        d.free.clearRetainingCapacity();
        if (d.picks.len > 0) d.gpa.free(d.picks);
        d.picks = &.{};
        const n = d.questions[i].options.len;
        if (n == 0) return;
        d.picks = try d.gpa.alloc(bool, n);
        @memset(d.picks, false);
    }

    fn appendRune(d: *Dialog, r: u21) void {
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(r, &buf) catch return;
        d.free.appendSlice(d.gpa, buf[0..n]) catch {};
    }

    fn backspace(d: *Dialog) void {
        var i = d.free.items.len;
        while (i > 0) {
            i -= 1;
            if (!oi.util.isContinuation(d.free.items[i])) break;
        }
        d.free.shrinkRetainingCapacity(i);
    }

    /// Up/down/left/right move, space toggles (several answers), typing starts
    /// a free-form answer, enter sends, esc dismisses the whole call.
    pub fn key(d: *Dialog, k: Key) Outcome {
        const q = d.questions[d.at];
        switch (k) {
            .up, .left, .shift_tab => if (d.cursor > 0) {
                d.cursor -= 1;
            },
            .down, .right, .tab => if (d.cursor + 1 < q.options.len) {
                d.cursor += 1;
            },
            .rune => |r| {
                // space toggles a multiple-choice option; otherwise it is text
                if (r == ' ' and q.multiple and d.cursor < d.picks.len) {
                    d.picks[d.cursor] = !d.picks[d.cursor];
                } else if (r >= 0x20 and r != 0x7f) d.appendRune(r);
            },
            .backspace, .word_backspace => d.backspace(),
            .ctrl_u => d.free.clearRetainingCapacity(),
            .enter => return d.confirm(q),
            .esc, .eof, .ctrl_c => return .dismissed,
            else => {},
        }
        return .idle;
    }

    fn confirm(d: *Dialog, q: Question) Outcome {
        var list: std.ArrayList([]const u8) = .empty;
        const typed = std.mem.trim(u8, d.free.items, " \t");
        const dupe = struct {
            fn f(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
                return a.dupe(u8, s);
            }
        }.f;
        if (q.multiple) {
            for (q.options, 0..) |o, i| {
                if (i < d.picks.len and d.picks[i]) {
                    list.append(d.gpa, dupe(d.gpa, o.label) catch return .idle) catch return .idle;
                }
            }
        }
        if (typed.len > 0) {
            list.append(d.gpa, dupe(d.gpa, typed) catch return .idle) catch return .idle;
        } else if (!q.multiple and q.options.len > 0 and list.items.len == 0) {
            list.append(d.gpa, dupe(d.gpa, q.options[d.cursor].label) catch return .idle) catch return .idle;
        }
        // nothing chosen and nothing typed: stay until there is an answer
        if (list.items.len == 0 and q.options.len > 0) return .idle;
        d.answers.append(d.gpa, list.toOwnedSlice(d.gpa) catch return .idle) catch return .idle;
        if (d.at + 1 < d.questions.len) {
            d.select(d.at + 1) catch return .idle;
            return .idle;
        }
        return .answered;
    }

    /// The client's answer document: one string list per question.
    pub fn payload(d: *const Dialog, a: Allocator) []const u8 {
        var b: std.ArrayList(u8) = .empty;
        b.appendSlice(a, "{\"answers\":[") catch return "{\"answers\":[]}";
        for (d.answers.items, 0..) |ans, i| {
            if (i > 0) b.append(a, ',') catch {};
            b.append(a, '[') catch {};
            for (ans, 0..) |s, j| {
                if (j > 0) b.append(a, ',') catch {};
                b.print(a, "{f}", .{oi.json.fmtString(s)}) catch {};
            }
            b.append(a, ']') catch {};
        }
        b.appendSlice(a, "]}") catch {};
        return b.items;
    }

    /// What the user chose, for the transcript.
    pub fn summary(d: *const Dialog, a: Allocator) []const u8 {
        var b: std.ArrayList(u8) = .empty;
        for (d.questions, 0..) |q, i| {
            const ans: []const []const u8 = if (i < d.answers.items.len) d.answers.items[i] else &.{};
            if (i > 0) b.appendSlice(a, " · ") catch {};
            b.print(a, "{s}: ", .{q.header}) catch {};
            if (ans.len == 0) {
                b.appendSlice(a, "unanswered") catch {};
            } else {
                for (ans, 0..) |s, j| {
                    if (j > 0) b.appendSlice(a, ", ") catch {};
                    b.appendSlice(a, s) catch {};
                }
            }
        }
        return b.items;
    }

    /// Draws the dialog above the input box at `box_y`.
    pub fn draw(d: *const Dialog, b: *scr.Buf, box_y: i32, a: Allocator) void {
        const q = d.questions[d.at];
        const w = b.w;
        if (w < 24) return;
        var rows: std.ArrayList([]scr.Cell) = .empty;
        scr.layoutAnsi(a, &rows, q.question, w - 6, 2, .{}) catch {};
        const cap: usize = 4;
        const cut = rows.items.len > cap;
        if (cut) rows.shrinkRetainingCapacity(cap);
        const text_rows: usize = rows.items.len;
        // leave the box the room the screen has above the input box
        const room: usize = @intCast(@max(box_y - 2, 6));
        var shown: usize = @min(q.options.len, @max(room - text_rows - 5, 2));
        if (shown == 0) shown = @min(q.options.len, 1);
        const total: i32 = @intCast(text_rows + shown + 5);
        const y = @max(1, box_y - total);
        d.frame(b, y, total, w, q);
        // a question longer than the cap ends in an ellipsis row
        const kept: usize = if (cut) text_rows - 1 else text_rows;
        for (rows.items[0..kept], 0..) |r, i| b.row(3, y + 1 + @as(i32, @intCast(i)), r, w - 6);
        if (cut) _ = b.text(3, y + @as(i32, @intCast(text_rows)), "…", .{ .fg = scr.gray });
        const oy = y + 2 + @as(i32, @intCast(text_rows));
        d.options(b, oy, q, shown, w);
        d.freeAnswer(b, oy + @as(i32, @intCast(shown)) + 1, y + total - 1, w);
    }

    /// The dialog's frame: the question's header (with progress) as the title.
    fn frame(d: *const Dialog, b: *scr.Buf, y: i32, total: i32, w: i32, q: Question) void {
        var title_buf: [128]u8 = undefined;
        const title = if (d.questions.len > 1)
            std.fmt.bufPrint(&title_buf, "{s} · {d}/{d}", .{ q.header, d.at + 1, d.questions.len }) catch q.header
        else
            q.header;
        b.box(0, y, w, total, .{ .fg = scr.cyan }, .{
            .title = title,
            .title_st = .{ .fg = scr.cyan, .attrs = .{ .bold = true } },
            .foot = if (q.multiple) "↑↓ move · space toggle · enter send · esc dismiss" else "↑↓ move · enter send · esc dismiss",
        });
    }

    /// A window of the options around the cursor, so a long list still fits.
    fn options(d: *const Dialog, b: *scr.Buf, oy: i32, q: Question, shown: usize, w: i32) void {
        var first: usize = 0;
        if (d.cursor >= shown) first = d.cursor + 1 - shown;
        for (0..shown) |i| {
            const at = first + i;
            if (at >= q.options.len) break;
            const o = q.options[at];
            const ry = oy + @as(i32, @intCast(i));
            const cur = at == d.cursor;
            const bg: u32 = if (cur) scr.sel_bg else 0;
            if (cur) b.fill(1, ry, w - 2, 1, .{ .bg = bg });
            _ = b.text(2, ry, if (cur) "›" else " ", .{ .fg = scr.cyan, .bg = bg, .attrs = .{ .bold = true } });
            const picked = q.multiple and at < d.picks.len and d.picks[at];
            const mark = if (q.multiple)
                (if (picked) "[x] " else "[ ] ")
            else if (cur) "● " else "○ ";
            var x = b.text(4, ry, mark, .{ .fg = if (picked or cur) scr.green else scr.gray, .bg = bg });
            x = b.textW(x, ry, o.label, .{ .fg = if (cur) scr.cyan else 0, .bg = bg, .attrs = .{ .bold = cur } }, w - 4 - x);
            if (o.description.len > 0 and x < w - 8) {
                _ = b.textW(x + 2, ry, o.description, .{ .fg = if (cur) scr.on_surface else scr.gray, .bg = bg }, w - 4 - x - 2);
            }
        }
    }

    /// The free-form answer, always available next to the options.
    fn freeAnswer(d: *const Dialog, b: *scr.Buf, fy: i32, bottom: i32, w: i32) void {
        if (fy >= bottom) return;
        _ = b.text(3, fy, "your answer", .{ .fg = scr.gray });
        const vx = 16;
        if (d.free.items.len > 0) {
            _ = b.textW(vx, fy, d.free.items, .{}, w - 4 - vx);
        } else {
            _ = b.textW(vx, fy, "type to answer in your own words", .{ .fg = scr.gray }, w - 4 - vx);
        }
    }
};
