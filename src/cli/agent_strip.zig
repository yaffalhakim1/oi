//! The sub-agent strip: this session's children, modelled on the web client's
//! chips (web/src/subagents.ts and components/subagents.tsx) — the same four
//! statuses, the same rules for reading a stop reason, the same lazy report.
//!
//! This file holds the list and the event reading; agent_strip_view.zig draws
//! the one-row strip and the detail box.

const std = @import("std");
const oi = @import("oi");
const scr = @import("screen.zig");

const Allocator = std.mem.Allocator;
const Kernel = oi.Kernel;
const json = oi.json;

pub const Status = enum {
    running,
    completed,
    cancelled,
    @"error",

    pub fn word(s: Status) []const u8 {
        return switch (s) {
            .running => "running",
            .completed => "completed",
            .cancelled => "cancelled",
            .@"error" => "error",
        };
    }
};

/// The status a child's stop reason means. Only a stop reason settles a child;
/// an empty one means it is still working.
pub fn statusFromStop(reason: []const u8, is_error: bool) Status {
    if (std.mem.eql(u8, reason, "cancelled")) return .cancelled;
    for ([_][]const u8{ "end_turn", "max_steps", "max_tokens", "stop_sequence" }) |ok| {
        if (std.mem.eql(u8, reason, ok)) return .completed;
    }
    if (reason.len > 0 or is_error) return .@"error";
    return .running;
}

/// One child the open session started.
pub const Item = struct {
    /// The child's own session.
    child: []const u8 = "",
    /// The parent's `agent` tool call.
    call: []const u8 = "",
    /// The profile name ("explore", "general").
    agent: []const u8 = "",
    task: []const u8 = "",
    worktree: []const u8 = "",
    /// A progress line while it runs, or why it failed.
    note: []const u8 = "",
    report: []const u8 = "",
    status: Status = .running,
    /// Bumped on every change, so the detail view knows to re-render.
    version: u32 = 0,
};

/// Columns a tab occupied in the last frame, for a click on the strip.
pub const Span = struct { x0: i32, x1: i32 };

pub const Strip = struct {
    gpa: Allocator,
    items: std.ArrayList(Item) = .empty,
    sel: usize = 0,
    /// The detail view for the selected child is on screen.
    open: bool = false,
    /// Rows scrolled down in the detail view.
    scroll: i32 = 0,
    /// A child was seen that the stored path has not been read for yet.
    stale: bool = true,
    // View state, written by agent_strip_view.zig.
    spans: std.ArrayList(Span) = .empty,
    strip_y: i32 = -1,
    cache: std.ArrayList([]scr.Cell) = .empty,
    cache_arena: std.heap.ArenaAllocator,
    cache_key: [4]i64 = .{ -1, -1, -1, -1 },

    pub fn init(gpa: Allocator) Strip {
        return .{ .gpa = gpa, .cache_arena = .init(gpa) };
    }

    pub fn deinit(st: *Strip) void {
        st.freeItems();
        st.items.deinit(st.gpa);
        st.spans.deinit(st.gpa);
        st.cache_arena.deinit();
    }

    pub fn isEmpty(st: *const Strip) bool {
        return st.items.items.len == 0;
    }

    pub fn selected(st: *Strip) ?*Item {
        if (st.sel >= st.items.items.len) return null;
        return &st.items.items[st.sel];
    }

    pub fn cycle(st: *Strip) void {
        if (st.items.items.len < 2) return;
        st.sel = (st.sel + 1) % st.items.items.len;
        st.scroll = 0;
    }

    pub fn scrollBy(st: *Strip, n: i32) void {
        st.scroll = @max(st.scroll + n, 0);
    }

    fn freeItems(st: *Strip) void {
        for (st.items.items) |it| {
            st.gpa.free(it.child);
            st.gpa.free(it.call);
            st.gpa.free(it.agent);
            st.gpa.free(it.task);
            st.gpa.free(it.worktree);
            st.gpa.free(it.note);
            st.gpa.free(it.report);
        }
        st.items.clearRetainingCapacity();
        st.cache_key = .{ -1, -1, -1, -1 };
    }

    // ---- reading the session ---------------------------------------------------------

    /// Rebuilds the list from the parent session's stored branch: a spawn names
    /// a child, its tool result or an `agent_report` settles it. This is the
    /// walk the web client makes over `subagentsFromHistory`.
    pub fn reload(st: *Strip, k: *Kernel, sid: []const u8) bool {
        st.stale = false;
        if (sid.len == 0) {
            st.freeItems();
            st.sel = 0;
            st.scroll = 0;
            st.open = false;
            return false;
        }
        var tmp: std.heap.ArenaAllocator = .init(st.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        const path = k.store.headPath(a, sid) catch return false;
        const keep_child = if (st.selected()) |it| a.dupe(u8, it.child) catch "" else "";
        st.freeItems();
        for (path) |ev| {
            const v = json.parseOrNull(a, ev.payload) orelse continue;
            if (std.mem.eql(u8, ev.kind, "agent_spawn")) {
                st.add(json.str(v, "child"), .{
                    .call = json.str(v, "call_id"),
                    .agent = json.str(v, "agent"),
                    .task = json.str(v, "description"),
                    .worktree = json.str(v, "worktree"),
                });
            } else if (std.mem.eql(u8, ev.kind, "agent_report")) {
                const it = st.findChild(json.str(v, "agent_id")) orelse continue;
                st.settleItem(it, json.str(v, "report"), statusFromStop(json.str(v, "status"), false));
            } else if (std.mem.eql(u8, ev.kind, "tool_result")) {
                const it = st.findCall(json.str(v, "tool_use_id")) orelse continue;
                st.fromResult(a, it, json.str(v, "content"), json.boolean(v, "is_error"));
            }
        }
        st.restore(keep_child);
        return true;
    }

    /// Applies one live update of a direct child (depth 1, this session).
    pub fn applyUpdate(st: *Strip, u: Kernel.Update) void {
        // agent_start names the parent's call as parent_tool_id; the child's
        // own tool_id is empty
        const call = if (u.parent_tool_id.len > 0) u.parent_tool_id else u.tool_id;
        const found = st.findChild(u.session_id);
        if (found == null) {
            if (u.kind != .agent_start) return;
            // the spawn event is not read yet: ask for a reload to learn the
            // task and the worktree, and show the child meanwhile
            st.stale = true;
            st.add(u.session_id, .{ .call = call, .agent = u.agent, .task = u.text });
            return;
        }
        const it = found.?;
        switch (u.kind) {
            .agent_start => {
                it.status = .running;
                st.set(&it.agent, u.agent);
                // a follow-up child has no parent call: keep the recorded one
                if (call.len > 0) st.set(&it.call, call);
                it.version += 1;
            },
            .agent_status => {
                st.set(&it.note, u.text);
                it.version += 1;
            },
            .tool_call => {
                st.set(&it.note, std.fmt.allocPrint(st.gpa, "{s} {s}", .{ u.tool_name, oi.util.firstLine(u.text, 80) }) catch u.text);
                it.version += 1;
            },
            .@"error" => {
                st.set(&it.note, std.fmt.allocPrint(st.gpa, "error: {s}", .{oi.util.firstLine(u.text, 120)}) catch u.text);
                it.version += 1;
            },
            .agent_end => {
                it.status = statusFromStop(u.text, u.is_error);
                st.set(&it.note, "");
                it.version += 1;
            },
            else => {},
        }
    }

    /// The parent's `agent` call settled: it carries a foreground child's
    /// report. A background spawn's greeting is not a report.
    pub fn settle(st: *Strip, call: []const u8, text: []const u8, is_error: bool) void {
        const it = st.findCall(call) orelse return;
        var tmp: std.heap.ArenaAllocator = .init(st.gpa);
        defer tmp.deinit();
        st.fromResult(tmp.allocator(), it, text, is_error);
    }

    /// Loads the report of a finished child from its own session when nothing
    /// has carried it to the parent yet (a background child's report arrives
    /// as a separate event, and a resumed session has no live child at all).
    pub fn fetchReport(st: *Strip, k: *Kernel) void {
        const it = st.selected() orelse return;
        if (it.report.len > 0 or it.status == .running or it.child.len == 0) return;
        var tmp: std.heap.ArenaAllocator = .init(st.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        const rep = oi.subagent.lastReport(k, a, it.child);
        if (rep.len == 0) return;
        st.set(&it.report, rep);
        it.version += 1;
    }

    fn fromResult(st: *Strip, a: Allocator, it: *Item, content: []const u8, is_error: bool) void {
        const body = reportOf(a, content);
        if (isBackgroundAck(body)) {
            it.status = .running;
            it.version += 1;
            return;
        }
        st.settleItem(it, body, statusFromStop(footerReason(content), is_error));
    }

    fn settleItem(st: *Strip, it: *Item, report: []const u8, status: Status) void {
        if (report.len > 0) st.set(&it.report, report);
        // a delivered report finishes the child even when it names no reason
        it.status = if (status == .running) .completed else status;
        it.version += 1;
    }

    /// Keeps the selection (and the detail view) on the same child across a
    /// rebuild, so a reload never moves the reader's place.
    fn restore(st: *Strip, child: []const u8) void {
        if (st.items.items.len == 0) {
            st.sel = 0;
            st.scroll = 0;
            st.open = false;
            return;
        }
        for (st.items.items, 0..) |it, i| {
            if (std.mem.eql(u8, it.child, child)) {
                st.sel = i;
                return;
            }
        }
        // the selected child is gone: close the view instead of showing another
        st.open = false;
        st.scroll = 0;
        st.sel = @min(st.sel, st.items.items.len - 1);
    }

    fn add(st: *Strip, child: []const u8, init_item: Item) void {
        if (child.len == 0 or st.findChild(child) != null) return;
        var it = init_item;
        it.child = st.gpa.dupe(u8, child) catch return;
        it.call = st.gpa.dupe(u8, init_item.call) catch "";
        it.agent = st.gpa.dupe(u8, init_item.agent) catch "";
        it.task = st.gpa.dupe(u8, init_item.task) catch "";
        it.worktree = st.gpa.dupe(u8, init_item.worktree) catch "";
        it.version = 1;
        st.items.append(st.gpa, it) catch {
            st.gpa.free(it.child);
            st.gpa.free(it.call);
            st.gpa.free(it.agent);
            st.gpa.free(it.task);
            st.gpa.free(it.worktree);
        };
    }

    /// Replaces one gpa-owned string field.
    fn set(st: *Strip, field: *[]const u8, value: []const u8) void {
        if (std.mem.eql(u8, field.*, value)) return;
        st.gpa.free(field.*);
        field.* = st.gpa.dupe(u8, value) catch "";
    }

    fn findChild(st: *const Strip, child: []const u8) ?*Item {
        if (child.len == 0) return null;
        for (st.items.items, 0..) |*it, i| {
            if (std.mem.eql(u8, it.child, child)) return &st.items.items[i];
        }
        return null;
    }

    fn findCall(st: *const Strip, call: []const u8) ?*Item {
        if (call.len == 0) return null;
        for (st.items.items, 0..) |*it, i| {
            if (std.mem.eql(u8, it.call, call)) return &st.items.items[i];
        }
        return null;
    }
};

// ---- reading a report --------------------------------------------------------------

/// The report inside a parent tool result: its taint frame and the footer are
/// framing, not answer.
pub fn reportOf(a: Allocator, content: []const u8) []const u8 {
    const unframed = oi.gate.stripTaintAlloc(a, content) catch content;
    const t = std.mem.trimEnd(u8, unframed, " \t\r\n");
    const nl = std.mem.findScalarLast(u8, t, '\n') orelse return oi.util.trimSpace(t);
    const last = t[nl + 1 ..];
    if (!std.mem.startsWith(u8, last, "[agent ") or !std.mem.endsWith(u8, last, "]")) return oi.util.trimSpace(t);
    return oi.util.trimSpace(t[0..nl]);
}

/// The stop reason a footer carries: "[agent explore · end_turn · …]".
pub fn footerReason(content: []const u8) []const u8 {
    const tag = "[agent ";
    const sep = " · ";
    const start = std.mem.find(u8, content, tag) orelse return "";
    const rest = content[start + tag.len ..];
    const d1 = std.mem.find(u8, rest, sep) orelse return "";
    const after = rest[d1 + sep.len ..];
    const d2 = std.mem.find(u8, after, sep) orelse return "";
    return after[0..d2];
}

/// The greeting a background spawn returns in place of a report.
pub fn isBackgroundAck(text: []const u8) bool {
    return std.mem.startsWith(u8, text, "Started background agent ") and
        std.mem.find(u8, text, "Its report will arrive as a message when it finishes") != null;
}

test {
    _ = @import("agent_strip_tests.zig");
}
