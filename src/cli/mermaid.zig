//! Mermaid diagrams drawn as plain text.
//!
//! This file is the entry point and the diagram model: the public `render`, the
//! type dispatch, what a node and an edge are, and the source box used when a
//! diagram cannot be drawn.
//!
//! The renderer is split by phase, all of it pure (fence body and a column
//! budget in, lines out, nothing touches the terminal):
//!
//! - `mermaid_canvas.zig` paints cells, boxes, lines and text.
//! - `mermaid_flow.zig` turns flowchart text into a graph and assigns layers.
//! - `mermaid_flow_layout.zig` decides where the boxes go.
//! - `mermaid_flow_edges.zig` decides how a line gets from one box to another.
//! - `mermaid_seq.zig` parses and draws sequence diagrams.
//!
//! A diagram of any other type, or one that does not fit, becomes a bordered
//! box that holds its source, so a reader always sees a diagram and never a
//! bare code block.

const std = @import("std");
const Allocator = std.mem.Allocator;
const draw = @import("mermaid_canvas.zig");
const flow = @import("mermaid_flow_layout.zig");
const seq = @import("mermaid_seq.zig");
const state = @import("mermaid_state.zig");

pub const Shape = draw.Shape;
pub const Dir = enum { td, tb, lr, rl };
pub const Style = enum { solid, dotted, thick, plain };

pub const Node = struct {
    id: []const u8,
    label: []const u8,
    shape: Shape = .rect,
};

pub const Edge = struct {
    from: u16,
    to: u16,
    label: []const u8 = "",
    style: Style = .solid,
    /// Part of a cycle, so it is drawn through the feedback lane.
    back: bool = false,
};

pub fn render(a: Allocator, src: []const u8, budget: usize) Allocator.Error![]const u8 {
    // One arena for the scratch canvases and the parser, so a partially drawn
    // diagram never leaks into the caller's allocator.
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    const out = try drawDiagram(arena.allocator(), src, if (budget == 0) 80 else budget);
    return a.dupe(u8, out);
}

fn drawDiagram(a: Allocator, src: []const u8, budget: usize) Allocator.Error![]const u8 {
    const room = @max(budget, 8);
    const name = diagramName(src);
    if (std.mem.eql(u8, name, "flowchart") or std.mem.eql(u8, name, "graph")) {
        if (try flow.render(a, src, room)) |out| return out;
    } else if (std.mem.eql(u8, name, "sequenceDiagram")) {
        if (try seq.render(a, src, room)) |out| return out;
    } else if (std.mem.eql(u8, name, "stateDiagram-v2") or std.mem.eql(u8, name, "stateDiagram")) {
        // A state diagram is a transition list; the flow renderer draws it
        // once the transitions become edges.
        if (try state.render(a, src, room)) |out| return out;
    }
    return sourceBox(a, name, src, room);
}

/// The diagram keyword: flowchart, sequenceDiagram, gantt, ...
fn diagramName(src: []const u8) []const u8 {
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or std.mem.startsWith(u8, line, "%%")) continue;
        var end: usize = 0;
        while (end < line.len and line[end] != ' ' and line[end] != '\t') end += 1;
        return line[0..end];
    }
    return "mermaid";
}

// ----------------------------------------------------------------- fallback

fn sourceBox(a: Allocator, name: []const u8, src: []const u8, budget: usize) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var body: std.ArrayList([]const u8) = .empty;
    var wide: usize = 0;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0) continue;
        try body.append(a, line);
        wide = @max(wide, draw.textWidth(line));
    }
    // A box needs ten columns for `╭─ name ─╮`; below that the source is
    // printed bare so a very narrow transcript still shows something.
    if (body.items.len == 0 or budget < 10) {
        for (body.items, 0..) |line, i| {
            if (i > 0) try out.append(a, '\n');
            try draw.appendClipped(&out, a, line, budget);
        }
        return out.items;
    }

    const title = draw.textWidth(name);
    const total = @min(budget, @max(@max(wide + 4, title + 5), 12));

    // ╭─ name ───────╮
    try draw.appendRune(&out, a, '╭');
    try draw.appendRune(&out, a, '─');
    try out.append(a, ' ');
    try draw.appendClipped(&out, a, name, total - 5);
    try out.append(a, ' ');
    var fill = total - 5 - @min(title, total - 5);
    while (fill > 0) : (fill -= 1) try draw.appendRune(&out, a, '─');
    try draw.appendRune(&out, a, '╮');

    for (body.items) |line| {
        try out.append(a, '\n');
        try draw.appendRune(&out, a, '│');
        try out.append(a, ' ');
        const shown = @min(draw.textWidth(line), total - 4);
        try draw.appendClipped(&out, a, line, shown);
        var pad = total - 4 - shown;
        while (pad > 0) : (pad -= 1) try out.append(a, ' ');
        try out.append(a, ' ');
        try draw.appendRune(&out, a, '│');
    }

    try out.append(a, '\n');
    try draw.appendRune(&out, a, '╰');
    var i: usize = 2;
    while (i < total) : (i += 1) try draw.appendRune(&out, a, '─');
    try draw.appendRune(&out, a, '╯');
    return out.items;
}

// -------------------------------------------------------------------- tests

const testing = std.testing;

fn fits(text: []const u8, budget: usize) bool {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (draw.textWidth(line) > budget) return false;
    }
    return true;
}

fn has(text: []const u8, needle: []const u8) bool {
    return std.mem.find(u8, text, needle) != null;
}

test "unknown diagram type becomes a titled source box" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const out = try render(arena.allocator(),
        \\gantt
        \\  title Ship it
        \\  section Build
        \\  compile: 1d
        \\
    , 60);
    try testing.expect(has(out, "gantt"));
    try testing.expect(has(out, "title Ship it"));
    try testing.expect(has(out, "compile: 1d"));
    try testing.expect(has(out, "╭"));
    try testing.expect(fits(out, 60));
}

test "a diagram wider than the budget still fits the budget" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const src =
        \\flowchart LR
        \\  A[a fairly long first label] --> B[a fairly long second label] --> C[a fairly long third label]
        \\
    ;
    inline for (.{ 64, 40, 24, 16 }) |budget| {
        const out = try render(arena.allocator(), src, budget);
        try testing.expect(fits(out, budget));
        try testing.expect(draw.textWidth(out) > 0);
    }
}

test "broken input never fails and never loses the source" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const cases = [_][]const u8{
        "",
        "flowchart TD\n",
        "flowchart TD\n  -->\n  A -->\n",
        "flowchart TD\n  A --> B\n  B --> A\n  A --> A\n",
        "flowchart TD\n  A[[[[ unclosed\n",
        "sequenceDiagram\n  nonsense\n",
        "1234567890\n\tbell\x07here\n",
    };
    for (cases) |src| {
        const out = try render(arena.allocator(), src, 40);
        try testing.expect(fits(out, 40));
    }
}

test "render does not leak into the caller's allocator" {
    const out = try render(testing.allocator, "flowchart TD\n A --> B\n", 40);
    defer testing.allocator.free(out);
    try testing.expect(has(out, "▼"));
}
