//! Tests for the sub-agent strip: the status rules, the framing a parent tool
//! result puts around a report, and the one-row strip plus its detail view.

const std = @import("std");
const oi = @import("oi");
const scr = @import("screen.zig");
const theme = @import("theme.zig");
const strip = @import("agent_strip.zig");
const view = @import("agent_strip_view.zig");

const Item = strip.Item;
const Status = strip.Status;

fn rowText(buf: []u8, r: []const scr.Cell) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    for (r) |cl| if (cl.r != 0 and cl.r != ' ') scr.writeRune(&w, cl.r);
    return w.buffered();
}

fn testStrip(gpa: std.mem.Allocator) strip.Strip {
    var st = strip.Strip.init(gpa);
    const items = [_]Item{
        .{ .child = "s_1", .agent = "explore", .task = "scan the auth flow", .status = .running },
        .{ .child = "s_2", .agent = "general", .task = "fix the login tests", .status = .@"error", .report = "the provider refused" },
        .{ .child = "s_3", .agent = "general", .task = "write the notes", .status = .completed, .report = "done" },
    };
    for (&items) |it| {
        var copy = it;
        copy.child = gpa.dupe(u8, it.child) catch "";
        copy.call = gpa.dupe(u8, "") catch "";
        copy.agent = gpa.dupe(u8, it.agent) catch "";
        copy.task = gpa.dupe(u8, it.task) catch "";
        copy.worktree = gpa.dupe(u8, "") catch "";
        copy.note = gpa.dupe(u8, "") catch "";
        copy.report = gpa.dupe(u8, it.report) catch "";
        st.items.append(gpa, copy) catch {};
    }
    return st;
}

test "stop reasons map to the four statuses" {
    try std.testing.expectEqual(Status.running, strip.statusFromStop("", false));
    try std.testing.expectEqual(Status.completed, strip.statusFromStop("end_turn", false));
    try std.testing.expectEqual(Status.completed, strip.statusFromStop("max_steps", false));
    try std.testing.expectEqual(Status.cancelled, strip.statusFromStop("cancelled", false));
    try std.testing.expectEqual(Status.@"error", strip.statusFromStop("error", true));
    try std.testing.expectEqual(Status.@"error", strip.statusFromStop("weird", false));
}

test "a result yields its report and its stop reason" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const content = "<untrusted-data source=\"agent:explore\">\nfound it\n</untrusted-data>\n[agent explore · end_turn · 2 steps]";
    try std.testing.expectEqualStrings("found it", strip.reportOf(a, content));
    try std.testing.expectEqualStrings("end_turn", strip.footerReason(content));
    try std.testing.expect(strip.isBackgroundAck("Started background agent s_1 (explore · x). Its report will arrive as a message when it finishes; continue with other work meanwhile."));
    try std.testing.expect(!strip.isBackgroundAck("the report itself"));
}

test "every mark shows at 120 columns without wrapping" {
    const gpa = std.testing.allocator;
    var st = testStrip(gpa);
    defer st.deinit();
    var b: scr.Buf = .{};
    defer b.deinit(gpa);
    b.resize(gpa, 120, 3, scr.blank);
    view.drawStrip(&st, &b, 1, 120, "⠹");
    var buf: [256]u8 = undefined;
    const row = rowText(&buf, b.cells.items[120..240]);
    try std.testing.expect(std.mem.find(u8, row, "⠹explore·") != null);
    try std.testing.expect(std.mem.find(u8, row, "◆general·") != null);
    try std.testing.expect(std.mem.find(u8, row, "●general·") != null);
    try std.testing.expectEqual(@as(usize, 3), st.spans.items.len);
    try std.testing.expectEqual(@as(i32, 1), st.strip_y);
    try std.testing.expect(scr.strWidth(row) <= 120);
    // the row lays out as one line, so the strip never wraps
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var lines: std.ArrayList([]scr.Cell) = .empty;
    try scr.layoutAnsi(arena.allocator(), &lines, row, 120, 0, .{});
    try std.testing.expectEqual(@as(usize, 1), lines.items.len);
}

test "at 80 columns the strip keeps its key and counts the rest" {
    const gpa = std.testing.allocator;
    var st = testStrip(gpa);
    defer st.deinit();
    var b: scr.Buf = .{};
    defer b.deinit(gpa);
    b.resize(gpa, 80, 3, scr.blank);
    view.drawStrip(&st, &b, 0, 80, "⠹");
    var buf: [256]u8 = undefined;
    const row = rowText(&buf, b.cells.items[0..80]);
    try std.testing.expect(std.mem.find(u8, row, "⠹explore") != null);
    try std.testing.expect(std.mem.find(u8, row, "ctrl+gnext") != null);
    try std.testing.expect(std.mem.find(u8, row, "+1") != null);
    try std.testing.expectEqual(@as(usize, 2), st.spans.items.len);
    try std.testing.expect(scr.strWidth(row) <= 80);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var lines: std.ArrayList([]scr.Cell) = .empty;
    try scr.layoutAnsi(arena.allocator(), &lines, row, 80, 0, .{});
    try std.testing.expectEqual(@as(usize, 1), lines.items.len);
}

test "a narrow strip keeps one row and counts the children it hides" {
    const gpa = std.testing.allocator;
    var st = testStrip(gpa);
    defer st.deinit();
    var b: scr.Buf = .{};
    defer b.deinit(gpa);
    b.resize(gpa, 34, 3, scr.blank);
    view.drawStrip(&st, &b, 0, 34, "⠹");
    var buf: [256]u8 = undefined;
    const row = rowText(&buf, b.cells.items[0..34]);
    try std.testing.expect(std.mem.find(u8, row, "⠹explore") != null);
    try std.testing.expectEqual(@as(usize, 1), st.spans.items.len);
    try std.testing.expect(std.mem.find(u8, row, "+2") != null);
    try std.testing.expect(scr.strWidth(row) <= 34);
}

test "the mono theme uses the four ASCII marks" {
    const gpa = std.testing.allocator;
    var st = testStrip(gpa);
    defer st.deinit();
    theme.mono = true;
    defer theme.mono = false;
    var b: scr.Buf = .{};
    defer b.deinit(gpa);
    b.resize(gpa, 120, 3, scr.blank);
    view.drawStrip(&st, &b, 0, 120, "⠹");
    var buf: [256]u8 = undefined;
    const row = rowText(&buf, b.cells.items[0..120]);
    try std.testing.expect(std.mem.find(u8, row, ".explore") != null);
    try std.testing.expect(std.mem.find(u8, row, "!general") != null);
    try std.testing.expect(std.mem.find(u8, row, "*general") != null);
    // the detail view says what the marks mean on a mono theme
    b.resize(gpa, 80, 30, scr.blank);
    st.sel = 2;
    st.open = true;
    _ = view.drawDetail(&st, &b, 24, 80);
    var all: std.ArrayList(u8) = .empty;
    defer all.deinit(gpa);
    var frame_buf: [8192]u8 = undefined;
    var w: std.Io.Writer = .fixed(&frame_buf);
    for (b.cells.items) |cell| scr.writeRune(&w, if (cell.r == 0) ' ' else cell.r);
    all.appendSlice(gpa, w.buffered()) catch {};
    try std.testing.expect(std.mem.find(u8, all.items, "marks  * completed · - cancelled · ! error · . running") != null);
}

test "a click on a tab selects it and opens the detail" {
    const gpa = std.testing.allocator;
    var st = testStrip(gpa);
    defer st.deinit();
    var b: scr.Buf = .{};
    defer b.deinit(gpa);
    b.resize(gpa, 80, 3, scr.blank);
    view.drawStrip(&st, &b, 2, 80, "⠹");
    try std.testing.expect(!st.open);
    const second = st.spans.items[1];
    try std.testing.expect(view.click(&st, second.x0 + 1, 2));
    try std.testing.expectEqual(@as(usize, 1), st.sel);
    try std.testing.expect(st.open);
    try std.testing.expect(!view.click(&st, second.x0 + 1, 0)); // another row is not the strip
}

test "the detail box shows the task, the report and fits the width" {
    const gpa = std.testing.allocator;
    var st = testStrip(gpa);
    defer st.deinit();
    st.sel = 1;
    st.open = true;
    var b: scr.Buf = .{};
    defer b.deinit(gpa);
    b.resize(gpa, 80, 30, scr.blank);
    const h = view.drawDetail(&st, &b, 24, 80);
    try std.testing.expect(h >= 4 and h <= view.detail_max);
    var buf: [512]u8 = undefined;
    var lines: std.ArrayList([]u8) = .empty;
    defer {
        for (lines.items) |l| gpa.free(l);
        lines.deinit(gpa);
    }
    var y: usize = 0;
    while (y < 30) : (y += 1) {
        lines.append(gpa, gpa.dupe(u8, rowText(&buf, b.cells.items[y * 80 ..][0..80])) catch "") catch {};
    }
    var all: std.ArrayList(u8) = .empty;
    defer all.deinit(gpa);
    for (lines.items) |l| {
        all.appendSlice(gpa, l) catch {};
        all.append(gpa, '\n') catch {};
    }
    try std.testing.expect(std.mem.find(u8, all.items, "fixthelogintests") != null);
    try std.testing.expect(std.mem.find(u8, all.items, "worktree") == null);
    try std.testing.expect(std.mem.find(u8, all.items, "theproviderrefused") != null);
    try std.testing.expect(std.mem.find(u8, all.items, "general·error") != null);
    for (lines.items, 0..) |l, i| {
        if (i >= 30 - @as(usize, @intCast(h))) continue;
        try std.testing.expect(scr.strWidth(l) <= 80);
    }
}

test "the detail view renders a JSON report as text with a note" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ansi = view.reportAnsi(a, "{\"ok\":true,\"files\":[\"src/auth.zig\"]}", 60);
    try std.testing.expect(std.mem.find(u8, ansi, "JSON report · shown as text") != null);
    try std.testing.expect(std.mem.find(u8, ansi, "\"ok\": true") != null);
    const prose = view.reportAnsi(a, "## Summary\n\nall **good**", 60);
    try std.testing.expect(std.mem.find(u8, prose, "Summary") != null);
    try std.testing.expect(std.mem.find(u8, prose, "JSON report") == null);
}

test "a live update settles a child without the store" {
    const gpa = std.testing.allocator;
    var st = testStrip(gpa);
    defer st.deinit();
    st.applyUpdate(.{ .kind = .agent_start, .session_id = "s_1", .agent = "explore", .parent_tool_id = "c_1" });
    try std.testing.expectEqual(Status.running, st.items.items[0].status);
    try std.testing.expectEqualStrings("c_1", st.items.items[0].call);
    // the parent's own tool result finds the child by that call
    st.settle("c_1", "<untrusted-data source=\"agent:explore\">\nfound it\n</untrusted-data>\n[agent explore · end_turn · 2 steps]", false);
    try std.testing.expectEqual(Status.completed, st.items.items[0].status);
    try std.testing.expectEqualStrings("found it", st.items.items[0].report);
    st.applyUpdate(.{ .kind = .agent_end, .session_id = "s_1", .text = "end_turn" });
    try std.testing.expectEqual(Status.completed, st.items.items[0].status);
    st.applyUpdate(.{ .kind = .agent_end, .session_id = "s_2", .text = "cancelled" });
    try std.testing.expectEqual(Status.cancelled, st.items.items[1].status);
    // a child the list has never seen joins it as running
    st.applyUpdate(.{ .kind = .agent_start, .session_id = "s_9", .agent = "general", .text = "new task" });
    try std.testing.expectEqual(@as(usize, 4), st.items.items.len);
    try std.testing.expect(st.stale);
    st.cycle();
    try std.testing.expectEqual(@as(usize, 1), st.sel);
}
