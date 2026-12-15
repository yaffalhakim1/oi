//! Drawing for the sub-agent strip: one row above the composer that never
//! wraps, and the detail box for the selected child. The list itself lives in
//! agent_strip.zig; the marks, colours and status rules follow the web client.

const std = @import("std");
const oi = @import("oi");
const scr = @import("screen.zig");
const theme = @import("theme.zig");
const Md = @import("markdown.zig");
const strip = @import("agent_strip.zig");

const Allocator = std.mem.Allocator;

const dim = Md.dim;
const reset = Md.reset;

/// The tallest the detail view gets; the task asks for about fourteen rows.
pub const detail_max = 14;
/// A report longer than this is cut: the layout is cheap, a megabyte is not.
const report_lines_max = 120;

const Strip = strip.Strip;
const Status = strip.Status;

fn mark(status: Status, spinner: []const u8) []const u8 {
    if (theme.mono) return switch (status) {
        .completed => "*",
        .cancelled => "-",
        .@"error" => "!",
        .running => ".",
    };
    return switch (status) {
        .completed => "●",
        .cancelled => "○",
        .@"error" => "◆",
        .running => spinner,
    };
}

fn color(status: Status) u32 {
    return switch (status) {
        .completed => scr.green,
        .cancelled => scr.gray,
        .@"error" => scr.red,
        .running => scr.yellow,
    };
}

/// What fits on the row: how many tabs, how wide their labels, and which key
/// hint survives the squeeze.
const Plan = struct {
    count: usize = 0,
    hint: []const u8 = "",
    /// Columns each task label may take.
    task_w: i32 = 0,
};

/// The key hint is worth its columns, so the tasks yield to it. Two tabs must
/// keep a readable label, which decides between the long and the short form.
fn plan(st: *const Strip, a: Allocator, avail: i32) Plan {
    const Hint = struct { text: []const u8, per_tab: i32 };
    const hints = [_]Hint{
        .{ .text = "ctrl+g next · enter open", .per_tab = 30 },
        .{ .text = "ctrl+g next", .per_tab = 26 },
        .{ .text = "ctrl+g", .per_tab = 0 },
    };
    const n = st.items.items.len;
    const tabs_considered: i32 = @intCast(@min(n, 2));
    var p = Plan{ .count = n };
    var tab_avail = avail;
    for (hints) |h| {
        const room = avail - scr.strWidth(h.text) - 3;
        if (room >= 24 and room >= h.per_tab * tabs_considered) {
            p.hint = h.text;
            tab_avail = room;
            break;
        }
    }
    // A tab is the mark, its name, " · " and the task; the task takes what is
    // left, shared evenly.
    const label_min: i32 = 8;
    const fixed = a.alloc(i32, n) catch return p;
    var min_sum: i32 = 0;
    for (st.items.items, 0..) |it, i| {
        fixed[i] = 2 + @min(scr.strWidth(it.agent), 14);
        min_sum += fixed[i] + 3 + label_min + (if (i > 0) @as(i32, 3) else 0);
    }
    if (min_sum > tab_avail) {
        var sum: i32 = 0;
        p.count = 0;
        for (st.items.items, 0..) |_, i| {
            const add = (if (i > 0) @as(i32, 3) else 0) + fixed[i] + 3 + label_min;
            if (sum + add > tab_avail - 4) break;
            sum += add;
            p.count += 1;
        }
        if (p.count == 0) {
            p.count = 1;
            sum = fixed[0] + 3 + label_min;
        }
        min_sum = sum;
    }
    const usable = if (p.count < n) tab_avail - 4 else tab_avail;
    p.task_w = @min(6 + @divTrunc(@max(usable - min_sum, 0), @as(i32, @intCast(p.count))), 24);
    return p;
}

/// Draws the one-row strip at `y`. `spinner` animates the running mark.
pub fn drawStrip(st: *Strip, b: *scr.Buf, y: i32, w: i32, spinner: []const u8) void {
    st.spans.clearRetainingCapacity();
    st.strip_y = y;
    const n = st.items.items.len;
    if (n == 0) return;
    var tmp: std.heap.ArenaAllocator = .init(st.gpa);
    defer tmp.deinit();
    const a = tmp.allocator();
    const limit = w - 2;
    const avail = limit - 2;
    if (avail < 8) return;
    const p = plan(st, a, avail);
    var x: i32 = 2;
    for (0..p.count) |i| {
        const it = &st.items.items[i];
        if (i > 0) x = b.textW(x, y, " │ ", .{ .fg = scr.gray }, limit - x);
        const x0 = x;
        const sel = i == st.sel;
        const attrs: scr.Attrs = .{ .bold = sel, .reverse = sel };
        x = b.textW(x, y, mark(it.status, spinner), .{ .fg = color(it.status), .attrs = attrs }, limit - x);
        const name = scr.fit(a, it.agent, @max(@min(scr.strWidth(it.agent), 14), 1));
        x = b.textW(x + 1, y, name, .{ .attrs = attrs }, limit - x);
        const budget = @min(scr.strWidth(it.task), p.task_w);
        if (budget >= 4) {
            x = b.textW(x, y, " · ", .{ .fg = scr.gray }, limit - x);
            x = b.textW(x, y, scr.fit(a, it.task, budget), .{ .fg = scr.gray }, limit - x);
        }
        st.spans.append(st.gpa, .{ .x0 = x0, .x1 = x }) catch {};
    }
    if (p.count < n) {
        var more_buf: [16]u8 = undefined;
        const more = std.fmt.bufPrint(&more_buf, " +{d}", .{n - p.count}) catch " +";
        x = b.textW(x, y, more, .{ .fg = scr.gray }, limit - x);
    }
    if (p.hint.len > 0) {
        _ = b.textW(limit - scr.strWidth(p.hint), y, p.hint, .{ .fg = scr.gray }, limit);
    }
}

/// A click on the strip: select the tab under `x` and open its detail.
pub fn click(st: *Strip, x: i32, y: i32) bool {
    if (y != st.strip_y or st.items.items.len == 0) return false;
    for (st.spans.items, 0..) |sp, i| {
        if (x < sp.x0 or x >= sp.x1) continue;
        st.sel = @min(i, st.items.items.len - 1);
        st.open = true;
        st.scroll = 0;
        return true;
    }
    // the row is the target even between tabs: open what is selected
    st.open = true;
    st.scroll = 0;
    return true;
}

fn buildDetail(st: *Strip, it: *const strip.Item, width: i32) void {
    const key = [4]i64{ width, @intCast(st.sel), it.version, st.scroll };
    if (std.mem.eql(i64, &st.cache_key, &key) and st.cache.items.len > 0) return;
    _ = st.cache_arena.reset(.retain_capacity);
    st.cache = .empty;
    const a = st.cache_arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    const W = @max(width - 4, 8);
    out.print(a, dim ++ "task" ++ reset ++ "  {s}\n", .{it.task}) catch {};
    if (it.worktree.len > 0) out.print(a, dim ++ "worktree" ++ reset ++ "  {s}\n", .{it.worktree}) catch {};
    if (it.note.len > 0) out.print(a, dim ++ "progress" ++ reset ++ "  {s}\n", .{it.note}) catch {};
    if (theme.mono) out.print(a, dim ++ "marks" ++ reset ++ "  * completed · - cancelled · ! error · . running\n", .{}) catch {};
    out.print(a, "\n" ++ dim ++ "report" ++ reset ++ "\n", .{}) catch {};
    if (it.report.len > 0) {
        const shown = cutLines(it.report, report_lines_max);
        out.print(a, "{s}\n", .{reportAnsi(a, shown.body, W)}) catch {};
        if (shown.cut) out.print(a, dim ++ "… the rest of the report is not shown" ++ reset ++ "\n", .{}) catch {};
    } else if (it.status == .running) {
        out.print(a, dim ++ "It is still working. Its report arrives when it ends." ++ reset ++ "\n", .{}) catch {};
    } else {
        out.print(a, dim ++ "No report was recorded." ++ reset ++ "\n", .{}) catch {};
    }
    scr.layoutAnsi(a, &st.cache, out.items, W, 0, .{}) catch {};
    st.cache_key = key;
}

/// Draws the detail box so its last row is `bottom` (the row above the strip).
/// Returns the rows it took.
pub fn drawDetail(st: *Strip, b: *scr.Buf, bottom: i32, w: i32) i32 {
    if (!st.open) return 0;
    const it = st.selected() orelse return 0;
    const max_h: i32 = @min(detail_max, bottom - 1);
    if (max_h < 4 or w < 20) return 0;
    buildDetail(st, it, w);
    const content: i32 = @intCast(st.cache.items.len);
    const want = @max(@min(max_h, content + 2), 4);
    const view = want - 2;
    st.scroll = std.math.clamp(st.scroll, 0, @max(content - view, 0));
    const y = bottom - want + 1;
    const foot = if (content > view) "↑↓ scroll · esc close · ctrl+g next" else "esc close · ctrl+g next";
    var title_buf: [96]u8 = undefined;
    const title = std.fmt.bufPrint(&title_buf, "{s} · {s}", .{ it.agent, it.status.word() }) catch it.agent;
    b.box(0, y, w, want, .{ .fg = scr.border }, .{
        .title = title,
        .title_st = .{ .fg = color(it.status), .attrs = .{ .bold = true } },
        .foot = foot,
    });
    var i: i32 = 0;
    while (i < view) : (i += 1) {
        const idx = st.scroll + i;
        if (idx >= content) break;
        const last = i == view - 1 and content > st.scroll + view;
        if (last) {
            const more = content - st.scroll - view;
            var more_buf: [96]u8 = undefined;
            const line = std.fmt.bufPrint(&more_buf, "… {d} more line{s}", .{ more, if (more == 1) "" else "s" }) catch "…";
            _ = b.textW(2, y + 1 + i, line, .{ .fg = scr.gray }, w - 4);
            break;
        }
        b.row(2, y + 1 + i, st.cache.items[@intCast(idx)], w - 4);
    }
    return want;
}

// ---- the report --------------------------------------------------------------------

/// A report as the transcript would draw it. A JSON report gets a pretty
/// printed body and a note: no module here renders structured fields, so the
/// text is the honest view (the web client has a field view).
pub fn reportAnsi(a: Allocator, report: []const u8, width: i32) []const u8 {
    const t = oi.util.trimSpace(report);
    var body = t;
    if (std.mem.startsWith(u8, t, "```")) {
        if (std.mem.findScalar(u8, t, '\n')) |nl| body = t[nl + 1 ..];
        if (std.mem.findLast(u8, body, "```")) |e| body = oi.util.trimSpace(body[0..e]);
    }
    if (oi.json.parseOrNull(a, body)) |v| {
        const pretty = oi.json.stringifyOpts(a, v, .{ .pretty = true }) catch body;
        return std.fmt.allocPrint(a, dim ++ "JSON report · shown as text, this view has no fields" ++ reset ++ "\n{s}", .{pretty}) catch body;
    }
    return Md.renderAll(a, t, @intCast(@max(width - 2, 8))) catch t;
}

fn cutLines(s: []const u8, n: usize) struct { body: []const u8, cut: bool } {
    var seen: usize = 0;
    for (s, 0..) |c, i| {
        if (c != '\n') continue;
        seen += 1;
        if (seen == n) return .{ .body = s[0..i], .cut = true };
    }
    return .{ .body = s, .cut = false };
}
