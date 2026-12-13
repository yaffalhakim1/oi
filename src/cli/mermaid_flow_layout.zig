//! Where the boxes go: layer geometry for both reading directions, and the
//! vertical chain used when nothing wider fits.
//!
//! This module owns the width ladder. Each rung either returns a drawing that
//! fits the budget or null, and the caller's next rung is narrower. Edges are
//! routed by `mermaid_flow_edges.zig` once the boxes are placed.

const std = @import("std");
const draw = @import("mermaid_canvas.zig");
const flow = @import("mermaid_flow.zig");
const edges = @import("mermaid_flow_edges.zig");
const Allocator = std.mem.Allocator;

const Box = draw.Box;
const Canvas = draw.Canvas;

/// Boxes as placed, plus the canvas they sit on. `lane_base` is the row or
/// column where feedback lanes start; only the horizontal layout uses it.
const Placement = struct { cv: Canvas, boxes: []Box, lane_base: usize };

pub fn render(a: Allocator, src: []const u8, budget: usize) Allocator.Error!?[]const u8 {
    var g = (try flow.parse(a, src)) orelse return null;
    const p = try flow.plan(&g, a);
    if (g.dir == .td or g.dir == .tb) {
        if (try vertical(a, &g, &p, budget, false)) |out| return out;
        if (try vertical(a, &g, &p, budget, true)) |out| return out;
    } else {
        if (try horizontal(a, &g, &p, budget, false)) |out| return out;
        if (try horizontal(a, &g, &p, budget, true)) |out| return out;
    }
    return try chain(a, &g, &p, budget);
}

fn nodeWidth(node: flow.Node) usize {
    return @min(draw.textWidth(node.label), draw.max_label) + 4;
}

fn laneCount(g: *flow.Graph, p: *const flow.Plan) usize {
    var lanes: usize = 0;
    for (g.edges.items) |e| {
        if (e.from != e.to and flow.needsLane(p, e)) lanes += 1;
    }
    return lanes;
}

// ---------------------------------------------------------------- top to bottom

fn vertical(a: Allocator, g: *flow.Graph, p: *const flow.Plan, budget: usize, compact: bool) Allocator.Error!?[]const u8 {
    var place = (try placeVertical(a, g, p, budget, compact)) orelse return null;
    try edges.drawVertical(a, &place.cv, g, p, place.boxes);
    return try place.cv.lines(a);
}

fn placeVertical(a: Allocator, g: *flow.Graph, p: *const flow.Plan, budget: usize, compact: bool) Allocator.Error!?Placement {
    const n = g.nodes.items.len;
    const widths = try a.alloc(usize, n);
    for (g.nodes.items, 0..) |node, i| widths[i] = nodeWidth(node);

    const hgap: usize = if (compact) 2 else 4;
    // Nine rows per gap is too tall for a transcript, so every gap uses the
    // same height and only the horizontal spacing shrinks.
    const vgap: usize = 3;
    const lanes = laneCount(g, p);
    const margin: usize = if (lanes > 0) 2 * lanes + 2 else 0;

    const layer_w = try a.alloc(usize, p.layers.len);
    var content_w: usize = 0;
    for (p.layers, 0..) |layer, li| {
        var total: usize = 0;
        for (layer.items, 0..) |node, k| {
            total += widths[node];
            if (k + 1 < layer.items.len) total += hgap;
        }
        layer_w[li] = total;
        content_w = @max(content_w, total);
    }
    if (margin + content_w > budget) return null;

    const layer_y = try a.alloc(usize, p.layers.len);
    var y: usize = 0;
    for (0..p.layers.len) |li| {
        layer_y[li] = y;
        y += 3;
        if (li + 1 < p.layers.len) y += vgap;
    }
    var cv = try Canvas.init(a, margin + content_w, y);

    const boxes = try a.alloc(Box, n);
    for (p.layers, 0..) |layer, li| {
        var x: usize = margin + (content_w - layer_w[li]) / 2;
        for (layer.items) |node| {
            boxes[node] = .{ .x = x, .y = layer_y[li], .w = widths[node] };
            x += widths[node] + hgap;
        }
    }
    for (g.nodes.items, 0..) |node, i| cv.box(boxes[i], node.label, node.shape);
    return .{ .cv = cv, .boxes = boxes, .lane_base = 0 };
}

// ---------------------------------------------------------------- left to right

fn horizontal(a: Allocator, g: *flow.Graph, p: *const flow.Plan, budget: usize, compact: bool) Allocator.Error!?[]const u8 {
    var place = (try placeHorizontal(a, g, p, budget, compact)) orelse return null;
    edges.drawHorizontal(&place.cv, g, p, place.boxes, place.lane_base);
    return try place.cv.lines(a);
}

fn placeHorizontal(a: Allocator, g: *flow.Graph, p: *const flow.Plan, budget: usize, compact: bool) Allocator.Error!?Placement {
    const n = g.nodes.items.len;
    const widths = try a.alloc(usize, n);
    for (g.nodes.items, 0..) |node, i| widths[i] = nodeWidth(node);

    const vgap: usize = if (compact) 1 else 2;
    const hgap: usize = if (compact) 4 else 6;
    const lanes = laneCount(g, p);

    const col_x = try a.alloc(usize, p.layers.len);
    const col_w = try a.alloc(usize, p.layers.len);
    // RL puts the roots on the right: only the column order flips, the glyphs
    // stay upright so labels read normally.
    const reversed = g.dir == .rl;
    const nlayers = p.layers.len;
    var x: usize = 0;
    // Columns are laid out in slot order, so the reversed case fills the right
    // side first.
    for (0..nlayers) |slot| {
        const li = if (reversed) nlayers - 1 - slot else slot;
        var w: usize = 0;
        for (p.layers[li].items) |node| w = @max(w, widths[node]);
        col_w[slot] = w;
        col_x[slot] = x;
        x += w + hgap;
    }
    const content_w = if (x >= hgap) x - hgap + 1 else 0;
    if (content_w > budget) return null;

    var tallest: usize = 0;
    for (p.layers) |layer| {
        const h = if (layer.items.len == 0) 0 else 3 * layer.items.len + vgap * (layer.items.len - 1);
        tallest = @max(tallest, h);
    }
    const lane_gap: usize = if (lanes > 0) 2 * lanes + 2 else 0;
    var cv = try Canvas.init(a, content_w, tallest + lane_gap);

    const boxes = try a.alloc(Box, n);
    for (p.layers, 0..) |layer, li| {
        const slot = if (reversed) nlayers - 1 - li else li;
        var y: usize = 0;
        for (layer.items) |node| {
            const w = widths[node];
            boxes[node] = .{ .x = col_x[slot] + (col_w[slot] - w) / 2, .y = y, .w = w };
            y += 3 + vgap;
        }
    }
    for (g.nodes.items, 0..) |node, i| cv.box(boxes[i], node.label, node.shape);
    return .{ .cv = cv, .boxes = boxes, .lane_base = tallest };
}

// --------------------------------------------------------------- vertical chain

fn chainOrder(a: Allocator, p: *const flow.Plan) Allocator.Error![]u16 {
    const n = p.layer_of.len;
    const order = try a.alloc(u16, n);
    for (order, 0..) |*slot, i| slot.* = @intCast(i);
    // Insertion sort by layer, then by document order.
    var i: usize = 1;
    while (i < n) : (i += 1) {
        const item = order[i];
        var j = i;
        while (j > 0 and p.layer_of[order[j - 1]] > p.layer_of[item]) : (j -= 1) {
            order[j] = order[j - 1];
        }
        order[j] = item;
    }
    return order;
}

fn chainLink(cv: *Canvas, g: *flow.Graph, from: u16, to: u16, mid: usize, next_mid: usize, y: usize) void {
    var label: []const u8 = "";
    var arrow = true;
    for (g.edges.items) |e| {
        if (e.from == from and e.to == to) {
            label = e.label;
            arrow = e.style != .plain;
        }
    }
    cv.vline(mid, y + 3, y + 3);
    if (mid != next_mid) {
        cv.hline(y + 3, mid, next_mid);
        cv.vline(next_mid, y + 3, y + 3);
    }
    if (arrow) cv.put(next_mid, y + 4, draw.arrow_down);
    if (label.len > 0) cv.text(@max(mid, next_mid) + 2, y + 4, label);
}

/// Last resort before the source box: every node on its own line.
fn chain(a: Allocator, g: *flow.Graph, p: *const flow.Plan, budget: usize) Allocator.Error!?[]const u8 {
    const n = g.nodes.items.len;
    if (n == 0) return null;
    const order = try chainOrder(a, p);

    var widest_wanted: usize = 0;
    for (g.nodes.items) |node| widest_wanted = @max(widest_wanted, nodeWidth(node));
    if (budget < 10) return null;

    // Under a tight budget a short label is better than a source dump, so the
    // chain shrinks the boxes instead of giving up.
    const widest = @min(widest_wanted, budget - 2);
    const label_room = @min(budget - widest - 1, 14);
    var cv = try Canvas.init(a, widest + 1 + label_room, 5 * n - 2);

    var y: usize = 0;
    for (order, 0..) |idx, k| {
        const node = g.nodes.items[idx];
        const w = @min(nodeWidth(node), widest);
        const bx = (widest - w) / 2;
        cv.box(.{ .x = bx, .y = y, .w = w }, node.label, node.shape);
        if (k + 1 < order.len) {
            const next_w = @min(nodeWidth(g.nodes.items[order[k + 1]]), widest);
            const next_mid = (widest - next_w) / 2 + (next_w - 1) / 2;
            chainLink(&cv, g, idx, order[k + 1], bx + (w - 1) / 2, next_mid, y);
        }
        y += 5;
    }
    return try cv.lines(a);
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

test "TD draws boxes, arrows and branch labels" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const out = (try render(arena.allocator(),
        \\flowchart TD
        \\  A[Start] --> B{Works?}
        \\  B -->|yes| C[Ship]
        \\  B -->|no| A
        \\
    , 78)) orelse return error.NoDiagram;
    try testing.expect(has(out, "Start"));
    try testing.expect(has(out, "Works?"));
    try testing.expect(has(out, "Ship"));
    try testing.expect(has(out, "yes"));
    try testing.expect(has(out, "no"));
    try testing.expect(has(out, "▼"));
    try testing.expect(has(out, "┌"));
    try testing.expect(has(out, "╱"));
    try testing.expect(!has(out, "-->"));
    try testing.expect(fits(out, 78));
}

test "LR runs left to right, RL keeps its labels upright" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const lr = (try render(arena.allocator(),
        \\graph LR
        \\  A[Build] --> B[Test] --> C[Ship]
        \\
    , 78)) orelse return error.NoDiagram;
    try testing.expect(has(lr, "Build"));
    try testing.expect(has(lr, "Test"));
    try testing.expect(has(lr, "Ship"));
    try testing.expect(has(lr, "▶"));
    try testing.expect(!has(lr, "▼"));
    try testing.expect(fits(lr, 78));

    const rl = (try render(arena.allocator(),
        \\flowchart RL
        \\  A[one] --> B[two]
        \\
    , 78)) orelse return error.NoDiagram;
    try testing.expect(has(rl, "one"));
    try testing.expect(has(rl, "two"));
    try testing.expect(has(rl, "◀"));
    try testing.expect(fits(rl, 78));
}

test "a downward chain when nothing else fits" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const out = (try render(arena.allocator(),
        \\flowchart LR
        \\  A[a fairly long first label] --> B[a fairly long second label] --> C[a fairly long third label]
        \\
    , 24)) orelse return error.NoDiagram;
    try testing.expect(fits(out, 24));
    try testing.expect(has(out, "▼"));
}
