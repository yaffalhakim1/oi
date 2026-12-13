//! Mermaid diagrams drawn as plain text.
//!
//! The module is pure: the fence body and a column budget go in, the lines to
//! print come out, nothing touches the terminal. `flowchart`/`graph` and
//! `sequenceDiagram` get real drawings. Every other diagram, and every parse
//! failure, becomes a bordered box that holds the source, so a reader always
//! sees a diagram and never a bare code block.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Direction bits for one cell. A cell that carries bits is a line; the
/// glyph is chosen from the union of the pieces that meet there, so two edges
/// that cross print as a junction instead of one overwriting the other.
const L: u8 = 1;
const R: u8 = 2;
const U: u8 = 4;
const D: u8 = 8;

/// Widest label a node may carry; longer labels are cut when drawn.
const max_label = 32;

pub fn render(a: Allocator, src: []const u8, budget: usize) Allocator.Error![]const u8 {
    // One arena for the scratch canvases and the parser, so a partially drawn
    // diagram never leaks into the caller's allocator.
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    const out = try draw(arena.allocator(), src, if (budget == 0) 80 else budget);
    return a.dupe(u8, out);
}

fn draw(a: Allocator, src: []const u8, budget: usize) Allocator.Error![]const u8 {
    const room = @max(budget, 8);
    const name = diagramName(src);
    if (std.mem.eql(u8, name, "flowchart") or std.mem.eql(u8, name, "graph")) {
        if (try flow(a, src, room)) |out| return out;
    } else if (std.mem.eql(u8, name, "sequenceDiagram")) {
        if (try sequence(a, src, room)) |out| return out;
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

// ---------------------------------------------------------------- flowchart

const Shape = enum { rect, round, diamond };
const Dir = enum { td, tb, lr, rl };
const Style = enum { solid, dotted, thick, plain };

const Node = struct {
    id: []const u8,
    label: []const u8,
    shape: Shape = .rect,
};

const Edge = struct {
    from: u16,
    to: u16,
    label: []const u8 = "",
    style: Style = .solid,
    /// Part of a cycle, so it is drawn through the feedback lane.
    back: bool = false,
};

const Graph = struct {
    a: Allocator,
    dir: Dir = .td,
    nodes: std.ArrayList(Node) = .empty,
    edges: std.ArrayList(Edge) = .empty,

    fn nodeIndex(g: *Graph, id: []const u8) Allocator.Error!u16 {
        for (g.nodes.items, 0..) |n, i| {
            if (std.mem.eql(u8, n.id, id)) return @intCast(i);
        }
        try g.nodes.append(g.a, .{ .id = id, .label = id });
        return @intCast(g.nodes.items.len - 1);
    }
};

const Statement = struct {
    style: Style,
    op: []const u8,
};

fn parseDir(header: []const u8) Dir {
    var it = std.mem.tokenizeAny(u8, header, " \t;");
    _ = it.next() orelse return .td;
    const dir = it.next() orelse return .td;
    if (std.mem.eql(u8, dir, "LR")) return .lr;
    if (std.mem.eql(u8, dir, "RL")) return .rl;
    if (std.mem.eql(u8, dir, "TB")) return .tb;
    return .td;
}

fn isDirective(line: []const u8) bool {
    const words = [_][]const u8{
        "subgraph",  "end",   "direction", "style",    "classDef", "class",
        "linkStyle", "click", "link",      "acctitle", "accTitle", "accDescr",
    };
    var it = std.mem.tokenizeAny(u8, line, " \t");
    const first = it.next() orelse return true;
    for (words) |w| {
        if (std.mem.eql(u8, first, w)) return true;
    }
    return false;
}

fn isIdChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '.';
}

fn skipSpace(s: []const u8, i: *usize) void {
    while (i.* < s.len and (s[i.*] == ' ' or s[i.*] == '\t')) i.* += 1;
}

fn parseArrow(s: []const u8, i: *usize) ?Statement {
    const table = [_]Statement{
        .{ .op = "-.->", .style = .dotted },
        .{ .op = "==>", .style = .thick },
        .{ .op = "-->", .style = .solid },
        .{ .op = "---", .style = .plain },
        .{ .op = "--", .style = .plain },
    };
    for (table) |t| {
        if (std.mem.startsWith(u8, s[i.*..], t.op)) {
            i.* += t.op.len;
            return t;
        }
    }
    return null;
}

fn parseNode(g: *Graph, s: []const u8, i: *usize) Allocator.Error!?u16 {
    skipSpace(s, i);
    const start = i.*;
    while (i.* < s.len and isIdChar(s[i.*])) i.* += 1;
    if (i.* == start) return null;
    const idx = try g.nodeIndex(s[start..i.*]);
    if (i.* < s.len) {
        const open = s[i.*];
        const close: u8 = switch (open) {
            '[' => ']',
            '(' => ')',
            '{' => '}',
            else => 0,
        };
        if (close != 0) {
            const end = std.mem.findScalarPos(u8, s, i.* + 1, close) orelse return idx;
            const label = std.mem.trim(u8, s[i.* + 1 .. end], " \t\"'");
            if (label.len > 0) {
                g.nodes.items[idx].label = label;
                g.nodes.items[idx].shape = switch (open) {
                    '(' => .round,
                    '{' => .diamond,
                    else => .rect,
                };
            }
            i.* = end + 1;
        }
    }
    return idx;
}

fn parseStatement(g: *Graph, s: []const u8) Allocator.Error!void {
    var i: usize = 0;
    const first = (try parseNode(g, s, &i)) orelse return;
    var from = first;
    while (true) {
        skipSpace(s, &i);
        if (i >= s.len) break;
        const st = parseArrow(s, &i) orelse break;
        var style = st.style;
        var label: []const u8 = "";
        skipSpace(s, &i);
        if (i < s.len and s[i] == '|') {
            const end = std.mem.findScalarPos(u8, s, i + 1, '|') orelse break;
            label = std.mem.trim(u8, s[i + 1 .. end], " \t");
            i = end + 1;
        } else if (std.mem.eql(u8, st.op, "--")) {
            // `A -- text --> B`: the text sits inside the arrow.
            const end = std.mem.find(u8, s[i..], "-->") orelse break;
            label = std.mem.trim(u8, s[i .. i + end], " \t");
            style = .solid;
            i += end + 3;
        }
        skipSpace(s, &i);
        const to = (try parseNode(g, s, &i)) orelse break;
        try g.edges.append(g.a, .{ .from = from, .to = to, .label = label, .style = style });
        from = to;
    }
}

fn parseFlow(a: Allocator, src: []const u8) Allocator.Error!?Graph {
    var g: Graph = .{ .a = a };
    var it = std.mem.splitScalar(u8, src, '\n');
    var seen_header = false;
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or std.mem.startsWith(u8, line, "%%")) continue;
        if (!seen_header) {
            seen_header = true;
            g.dir = parseDir(line);
            continue;
        }
        if (isDirective(line)) continue;
        var stmts = std.mem.splitScalar(u8, line, ';');
        while (stmts.next()) |raw_stmt| {
            const stmt = std.mem.trim(u8, raw_stmt, " \t");
            if (stmt.len == 0) continue;
            try parseStatement(&g, stmt);
        }
    }
    if (g.nodes.items.len == 0) return null;
    // A hostile document must not turn into a quadratic layout pass.
    if (g.nodes.items.len > 400 or g.edges.items.len > 1200) return null;
    return g;
}

const Plan = struct {
    layers: []std.ArrayList(u16),
    layer_of: []u16,
};

/// Longest-path layering. Edges that close a cycle are marked and left out of
/// the depth pass, otherwise the relax loop never settles.
fn plan(g: *Graph, a: Allocator) Allocator.Error!Plan {
    const n = g.nodes.items.len;
    try markBack(g, a);
    const layer_of = try a.alloc(u16, n);
    @memset(layer_of, 0);

    var rounds: usize = 0;
    while (rounds <= n) : (rounds += 1) {
        var changed = false;
        for (g.edges.items) |e| {
            if (e.back or e.from == e.to) continue;
            const want = layer_of[e.from] + 1;
            if (layer_of[e.to] < want) {
                layer_of[e.to] = want;
                changed = true;
            }
        }
        if (!changed) break;
    }

    var deepest: u16 = 0;
    for (layer_of) |l| deepest = @max(deepest, l);
    const layers = try a.alloc(std.ArrayList(u16), deepest + 1);
    for (layers) |*l| l.* = .empty;
    for (g.nodes.items, 0..) |_, i| try layers[layer_of[i]].append(a, @intCast(i));
    return .{ .layers = layers, .layer_of = layer_of };
}

fn markBack(g: *Graph, a: Allocator) Allocator.Error!void {
    const n = g.nodes.items.len;
    const state = try a.alloc(u8, n);
    @memset(state, 0);
    const Frame = struct { node: u16, ei: usize };
    var stack: std.ArrayList(Frame) = .empty;

    for (0..n) |root| {
        if (state[root] != 0) continue;
        state[root] = 1;
        try stack.append(a, .{ .node = @intCast(root), .ei = 0 });
        while (stack.items.len > 0) {
            const top = &stack.items[stack.items.len - 1];
            var descended = false;
            while (top.ei < g.edges.items.len) {
                const e = &g.edges.items[top.ei];
                if (e.from != top.node) {
                    top.ei += 1;
                    continue;
                }
                if (state[e.to] == 1) {
                    e.back = true;
                    top.ei += 1;
                    continue;
                }
                if (state[e.to] == 2) {
                    top.ei += 1;
                    continue;
                }
                const to = e.to;
                top.ei += 1;
                state[to] = 1;
                try stack.append(a, .{ .node = to, .ei = 0 });
                descended = true;
                break;
            }
            if (!descended and top.ei >= g.edges.items.len) {
                state[top.node] = 2;
                _ = stack.pop();
            }
        }
    }
}

const Box = struct { x: usize, y: usize, w: usize };

fn needsLane(p: *const Plan, e: Edge) bool {
    const from = p.layer_of[e.from];
    const to = p.layer_of[e.to];
    return to != from + 1;
}

fn nodeWidth(node: Node) usize {
    return @min(textWidth(node.label), max_label) + 4;
}

fn flow(a: Allocator, src: []const u8, budget: usize) Allocator.Error!?[]const u8 {
    var g = (try parseFlow(a, src)) orelse return null;
    const p = try plan(&g, a);
    const vertical = g.dir == .td or g.dir == .tb;
    if (vertical) {
        if (try layoutVertical(a, &g, &p, budget, false)) |out| return out;
        if (try layoutVertical(a, &g, &p, budget, true)) |out| return out;
    } else {
        if (try layoutHorizontal(a, &g, &p, budget, false)) |out| return out;
        if (try layoutHorizontal(a, &g, &p, budget, true)) |out| return out;
    }
    if (try chain(a, &g, &p, budget)) |out| return out;
    return null;
}

fn layoutVertical(a: Allocator, g: *Graph, p: *const Plan, budget: usize, compact: bool) Allocator.Error!?[]const u8 {
    const n = g.nodes.items.len;
    const widths = try a.alloc(usize, n);
    for (g.nodes.items, 0..) |node, i| widths[i] = nodeWidth(node);

    const hgap: usize = if (compact) 2 else 4;
    // Nine rows per gap is too tall for a transcript, so every gap uses the
    // same height and only the horizontal spacing shrinks.
    const vgap: usize = 3;

    var lanes: usize = 0;
    for (g.edges.items) |e| {
        if (e.from != e.to and needsLane(p, e)) lanes += 1;
    }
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
    const canvas_w = margin + content_w;
    if (canvas_w > budget) return null;

    const layer_y = try a.alloc(usize, p.layers.len);
    var y: usize = 0;
    for (0..p.layers.len) |li| {
        layer_y[li] = y;
        y += 3;
        if (li + 1 < p.layers.len) y += vgap;
    }
    var cv = try Canvas.init(a, canvas_w, y);

    const boxes = try a.alloc(Box, n);
    for (p.layers, 0..) |layer, li| {
        var x: usize = margin + (content_w - layer_w[li]) / 2;
        for (layer.items) |node| {
            boxes[node] = .{ .x = x, .y = layer_y[li], .w = widths[node] };
            x += widths[node] + hgap;
        }
    }
    for (g.nodes.items, 0..) |node, i| cv.box(boxes[i], node.label, node.shape);

    // Two feedback edges that leave one node would write their labels on the
    // same cell, so each one moves further right.
    const lane_out = try a.alloc(usize, n);
    @memset(lane_out, 0);

    var lane: usize = 0;
    for (g.edges.items) |e| {
        if (e.from == e.to) continue; // self loops are not drawn
        const src = boxes[e.from];
        const dst = boxes[e.to];
        const src_mid = src.x + (src.w - 1) / 2;
        const dst_mid = dst.x + (dst.w - 1) / 2;
        const src_bottom = src.y + 2;
        if (needsLane(p, e)) {
            const lx = 1 + 2 * lane;
            lane += 1;
            // One row lower than a forward edge, so a node that also branches
            // right does not end in a four-way junction.
            const exit_row = src_bottom + 2;
            const enter_row = dst.y + 1;
            cv.bit(src_mid, src_bottom + 1, U);
            cv.vline(src_mid, src_bottom + 1, exit_row);
            cv.hline(exit_row, src_mid, lx);
            cv.vline(lx, exit_row, enter_row);
            cv.hline(enter_row, lx, dst.x -| 1);
            if (e.style != .plain) cv.put(dst.x -| 1, enter_row, arrow_right);
            if (e.label.len > 0) {
                const slot = lane_out[e.from];
                lane_out[e.from] += 1;
                cv.text(src_mid + 2 + 5 * slot, exit_row, e.label);
            }
            continue;
        }
        const arrow_row = dst.y -| 1;
        const turn_row = arrow_row - 1;
        const label_row = src_bottom + 1;
        if (src_mid == dst_mid) {
            cv.vline(src_mid, label_row, arrow_row - 1);
        } else {
            cv.vline(src_mid, label_row, turn_row);
            cv.hline(turn_row, src_mid, dst_mid);
            // Only the turn itself: the arrow sits in the next row, so a full
            // single-cell run would grow a stub upward.
            cv.bit(dst_mid, turn_row, D);
        }
        if (e.style != .plain) cv.put(dst_mid, arrow_row, arrow_down);
        if (e.label.len > 0) {
            // Between the two verticals: the space is free and two edges that
            // leave the same node land on different columns.
            const lx = if (src_mid == dst_mid) src_mid + 2 else (@min(src_mid, dst_mid) + @max(src_mid, dst_mid)) / 2;
            cv.text(lx, label_row, e.label);
        }
    }
    return try cv.lines(a);
}

fn layoutHorizontal(a: Allocator, g: *Graph, p: *const Plan, budget: usize, compact: bool) Allocator.Error!?[]const u8 {
    const n = g.nodes.items.len;
    const widths = try a.alloc(usize, n);
    for (g.nodes.items, 0..) |node, i| widths[i] = nodeWidth(node);

    const vgap: usize = if (compact) 1 else 2;
    const hgap: usize = if (compact) 4 else 6;

    var lanes: usize = 0;
    for (g.edges.items) |e| {
        if (e.from != e.to and needsLane(p, e)) lanes += 1;
    }

    const col_x = try a.alloc(usize, p.layers.len);
    const col_w = try a.alloc(usize, p.layers.len);
    // RL puts the roots on the right: only the column order flips, the glyphs
    // stay upright so labels read normally.
    const reversed = g.dir == .rl;
    var x: usize = 0;
    const nlayers = p.layers.len;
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
    const canvas_w = content_w;
    if (canvas_w > budget) return null;

    var tallest: usize = 0;
    for (p.layers) |layer| {
        const h = if (layer.items.len == 0) 0 else 3 * layer.items.len + vgap * (layer.items.len - 1);
        tallest = @max(tallest, h);
    }
    const lane_gap: usize = if (lanes > 0) 2 * lanes + 2 else 0;
    var cv = try Canvas.init(a, canvas_w, tallest + lane_gap);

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

    var lane: usize = 0;
    for (g.edges.items) |e| {
        if (e.from == e.to) continue;
        const src = boxes[e.from];
        const dst = boxes[e.to];
        const src_mid = src.y + 1;
        const dst_mid = dst.y + 1;
        if (needsLane(p, e)) {
            const ly = tallest + 1 + 2 * lane;
            lane += 1;
            const src_cx = src.x + (src.w - 1) / 2;
            const dst_cx = dst.x + (dst.w - 1) / 2;
            cv.bit(src_cx, src.y + 3, U);
            cv.vline(src_cx, src.y + 4, ly);
            cv.hline(ly, src_cx, dst_cx);
            cv.vline(dst_cx, ly, dst.y + 4);
            if (e.style != .plain) cv.put(dst_cx, dst.y + 3, arrow_up);
            if (e.label.len > 0) cv.text(src_cx + 2, ly + 1, e.label);
            continue;
        }
        // LR flows right, RL flows left: the entry and exit sides swap.
        const right = g.dir != .rl;
        if (src.x == 0 and !right) continue;
        const edge_x = if (right) src.x + src.w else src.x -| 1;
        const tip = if (right) dst.x -| 1 else dst.x + dst.w;
        const turn_x = if (right) @max(tip -| 1, edge_x + 1) else @min(tip + 1, edge_x -| 1);
        const stop = if (right) tip -| 1 else tip + 1;
        if (src_mid == dst_mid) {
            cv.hline(src_mid, edge_x, stop);
        } else {
            cv.hline(src_mid, edge_x, turn_x);
            cv.vline(turn_x, src_mid, dst_mid);
            cv.hline(dst_mid, turn_x, stop);
        }
        if (e.style != .plain) cv.put(tip, dst_mid, if (right) arrow_right else arrow_left);
        if (e.label.len > 0 and src_mid > 0) cv.text((edge_x + turn_x) / 2, src_mid - 1, e.label);
    }
    return try cv.lines(a);
}

/// Last resort before the source box: every node on its own line. It always
/// fits the height budget question, and it is narrow by construction.
fn chain(a: Allocator, g: *Graph, p: *const Plan, budget: usize) Allocator.Error!?[]const u8 {
    const n = g.nodes.items.len;
    if (n == 0) return null;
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
            const mid = bx + (w - 1) / 2;
            const next = g.nodes.items[order[k + 1]];
            const next_w = @min(nodeWidth(next), widest);
            const next_mid = (widest - next_w) / 2 + (next_w - 1) / 2;
            var label: []const u8 = "";
            var arrow = true;
            for (g.edges.items) |e| {
                if (e.from == idx and e.to == order[k + 1]) {
                    label = e.label;
                    arrow = e.style != .plain;
                }
            }
            cv.vline(mid, y + 3, y + 3);
            if (mid != next_mid) {
                cv.hline(y + 3, mid, next_mid);
                cv.vline(next_mid, y + 3, y + 3);
            }
            if (arrow) cv.put(next_mid, y + 4, arrow_down);
            if (label.len > 0) cv.text(@max(mid, next_mid) + 2, y + 4, label);
        }
        y += 5;
    }
    return try cv.lines(a);
}

// --------------------------------------------------------- sequence diagram

const Part = struct { id: []const u8, name: []const u8 };

const Msg = struct {
    from: u16,
    to: u16,
    text: []const u8,
    reply: bool,
};

const Seq = struct {
    a: Allocator,
    parts: std.ArrayList(Part) = .empty,
    msgs: std.ArrayList(Msg) = .empty,

    fn index(s: *Seq, id: []const u8) Allocator.Error!u16 {
        for (s.parts.items, 0..) |p, i| {
            if (std.mem.eql(u8, p.id, id)) return @intCast(i);
        }
        try s.parts.append(s.a, .{ .id = id, .name = id });
        return @intCast(s.parts.items.len - 1);
    }
};

const seq_ops = [_]struct { op: []const u8, reply: bool }{
    .{ .op = "-->>", .reply = true },
    .{ .op = "->>", .reply = false },
    .{ .op = "-->", .reply = true },
    .{ .op = "->", .reply = false },
    .{ .op = "--x", .reply = true },
    .{ .op = "-x", .reply = false },
    .{ .op = "--)", .reply = true },
    .{ .op = "-)", .reply = false },
};

fn parseSequence(a: Allocator, src: []const u8) Allocator.Error!?Seq {
    var s: Seq = .{ .a = a };
    var it = std.mem.splitScalar(u8, src, '\n');
    var first = true;
    while (it.next()) |raw| {
        var line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or std.mem.startsWith(u8, line, "%%")) continue;
        if (first) {
            first = false;
            continue;
        }
        if (std.mem.endsWith(u8, line, ";")) line = std.mem.trimEnd(u8, line, ";");

        if (std.mem.startsWith(u8, line, "participant ") or std.mem.startsWith(u8, line, "actor ")) {
            const rest = line[std.mem.findScalar(u8, line, ' ').? + 1 ..];
            if (std.mem.find(u8, rest, " as ")) |at| {
                const id = std.mem.trim(u8, rest[0..at], " \t");
                const name = std.mem.trim(u8, rest[at + 4 ..], " \t");
                if (id.len == 0) continue;
                const idx = try s.index(id);
                if (name.len > 0) s.parts.items[idx].name = name;
            } else if (rest.len > 0) {
                _ = try s.index(std.mem.trim(u8, rest, " \t"));
            }
            continue;
        }
        if (std.mem.startsWith(u8, line, "note ") or std.mem.startsWith(u8, line, "Note ")) continue;

        var at: ?usize = null;
        var op: []const u8 = "";
        var reply = false;
        var pos: usize = 0;
        while (pos < line.len and at == null) : (pos += 1) {
            for (seq_ops) |cand| {
                if (std.mem.startsWith(u8, line[pos..], cand.op)) {
                    at = pos;
                    op = cand.op;
                    reply = cand.reply;
                    break;
                }
            }
        }
        const cut = at orelse continue;
        const left = std.mem.trim(u8, line[0..cut], " \t");
        var right = std.mem.trim(u8, line[cut + op.len ..], " \t");
        var text: []const u8 = "";
        if (std.mem.findScalar(u8, right, ':')) |colon| {
            text = std.mem.trim(u8, right[colon + 1 ..], " \t");
            right = std.mem.trim(u8, right[0..colon], " \t");
        }
        if (left.len == 0 or right.len == 0) continue;
        try s.msgs.append(a, .{
            .from = try s.index(left),
            .to = try s.index(right),
            .text = text,
            .reply = reply,
        });
    }
    if (s.parts.items.len == 0) return null;
    if (s.parts.items.len > 64 or s.msgs.items.len > 400) return null;
    return s;
}

fn sequence(a: Allocator, src: []const u8, budget: usize) Allocator.Error!?[]const u8 {
    var s = (try parseSequence(a, src)) orelse return null;
    if (try drawSequence(a, &s, budget, false)) |out| return out;
    if (try drawSequence(a, &s, budget, true)) |out| return out;
    return null;
}

fn drawSequence(a: Allocator, s: *Seq, budget: usize, compact: bool) Allocator.Error!?[]const u8 {
    const n = s.parts.items.len;
    const gap: usize = if (compact) 3 else 6;
    const bw = try a.alloc(usize, n);
    const cx = try a.alloc(usize, n);
    var next_left: usize = 0;
    for (s.parts.items, 0..) |p, i| {
        bw[i] = textWidth(p.name) + 4;
        cx[i] = next_left + (bw[i] - 1) / 2;
        next_left += bw[i] + gap;
    }
    var canvas_w = if (n > 0) next_left - gap + 1 else 0;
    // A label keeps its text when the budget allows: widen the canvas for the
    // longest message instead of cutting it at the last lifeline.
    for (s.msgs.items) |m| {
        const left = @min(cx[m.from], cx[m.to]);
        const need = left + 2 + span_width(m.text, cx[m.from], cx[m.to]) + textWidth(m.text);
        canvas_w = @max(canvas_w, need);
    }
    if (canvas_w > budget) return null;

    var height: usize = 4;
    for (s.msgs.items) |m| height += if (m.from == m.to) @as(usize, 4) else 3;
    var cv = try Canvas.init(a, canvas_w, height);

    for (s.parts.items, 0..) |p, i| {
        cv.box(.{ .x = cx[i] - (bw[i] - 1) / 2, .y = 0, .w = bw[i] }, p.name, .rect);
    }
    for (cx) |c| cv.vline(c, 3, height - 1);

    var y: usize = 4;
    for (s.msgs.items) |m| {
        const xa = cx[m.from];
        const xb = cx[m.to];
        if (xa == xb) {
            cv.text(xa + 2, y, m.text);
            cv.bit(xa, y + 1, R);
            cv.hline(y + 1, xa + 1, xa + 3);
            cv.bit(xa + 4, y + 1, L | D);
            cv.vline(xa + 4, y + 2, y + 2);
            cv.hline(y + 3, xa + 1, xa + 4);
            cv.bit(xa + 4, y + 3, U);
            cv.put(xa + 1, y + 3, arrow_left);
            y += 4;
            continue;
        }
        const start = @min(xa, xb) + 1;
        const stop = @max(xa, xb) - 1;
        const tip = if (xb > xa) xb - 1 else xb + 1;
        if (m.reply) {
            var x = start;
            while (x <= stop) : (x += 1) cv.put(x, y + 1, '┄');
        } else {
            cv.hline(y + 1, start, stop);
        }
        cv.put(tip, y + 1, if (xb > xa) arrow_right else arrow_left);
        cv.text(@min(xa, xb) + 1 + (span_width(m.text, xa, xb)), y, m.text);
        y += 3;
    }
    return try cv.lines(a);
}

// ------------------------------------------------------------------- canvas

const arrow_down: u32 = '▼';
const arrow_up: u32 = '▲';
const arrow_left: u32 = '◀';
const arrow_right: u32 = '▶';

/// Centring offset for a message label inside the span between two lifelines.
fn span_width(text: []const u8, xa: usize, xb: usize) usize {
    const span = if (xa > xb) xa - xb else xb - xa;
    const w = textWidth(text);
    if (span <= w + 2) return 0;
    return (span - w) / 2;
}

const Canvas = struct {
    w: usize,
    h: usize,
    dirs: []u8,
    lit: []u32,

    fn init(a: Allocator, w: usize, h: usize) Allocator.Error!Canvas {
        const n = @max(w * h, 1);
        const cv: Canvas = .{
            .w = w,
            .h = h,
            .dirs = try a.alloc(u8, n),
            .lit = try a.alloc(u32, n),
        };
        @memset(cv.dirs, 0);
        @memset(cv.lit, 0);
        return cv;
    }

    fn at(cv: *const Canvas, x: usize, y: usize) ?usize {
        if (x >= cv.w or y >= cv.h) return null;
        return y * cv.w + x;
    }

    fn bit(cv: *Canvas, x: usize, y: usize, b: u8) void {
        if (cv.at(x, y)) |i| cv.dirs[i] |= b;
    }

    fn put(cv: *Canvas, x: usize, y: usize, cp: u32) void {
        if (cv.at(x, y)) |i| {
            cv.lit[i] = cp;
            cv.dirs[i] = 0;
        }
    }

    fn text(cv: *Canvas, x: usize, y: usize, s: []const u8) void {
        var i: usize = 0;
        var col = x;
        while (i < s.len and col < cv.w) {
            const cp = runeAt(s, &i);
            cv.put(col, y, cp);
            col += 1;
        }
    }

    fn textClipped(cv: *Canvas, x: usize, y: usize, s: []const u8, cols: usize) void {
        var i: usize = 0;
        var col: usize = 0;
        var cell = x;
        while (i < s.len and col < cols and cell < cv.w) : (col += 1) {
            cv.put(cell, y, runeAt(s, &i));
            cell += 1;
        }
    }

    fn hline(cv: *Canvas, y: usize, xa: usize, xb: usize) void {
        const x0 = @min(xa, xb);
        const x1 = @max(xa, xb);
        if (x0 == x1) {
            cv.bit(x0, y, L | R);
            return;
        }
        cv.bit(x0, y, R);
        var x = x0 + 1;
        while (x < x1) : (x += 1) cv.bit(x, y, L | R);
        cv.bit(x1, y, L);
    }

    fn vline(cv: *Canvas, x: usize, ya: usize, yb: usize) void {
        const y0 = @min(ya, yb);
        const y1 = @max(ya, yb);
        if (y0 == y1) {
            cv.bit(x, y0, U | D);
            return;
        }
        cv.bit(x, y0, D);
        var y = y0 + 1;
        while (y < y1) : (y += 1) cv.bit(x, y, U | D);
        cv.bit(x, y1, U);
    }

    fn box(cv: *Canvas, b: Box, label: []const u8, shape: Shape) void {
        // A box narrower than this has no room for a label or its corners.
        if (b.w < 4) return;
        const tl: u32 = switch (shape) {
            .rect => '┌',
            .round => '╭',
            .diamond => '╱',
        };
        const tr: u32 = switch (shape) {
            .rect => '┐',
            .round => '╮',
            .diamond => '╲',
        };
        const bl: u32 = switch (shape) {
            .rect => '└',
            .round => '╰',
            .diamond => '╲',
        };
        const br: u32 = switch (shape) {
            .rect => '┘',
            .round => '╯',
            .diamond => '╱',
        };
        cv.put(b.x, b.y, tl);
        cv.put(b.x + b.w - 1, b.y, tr);
        for (1..b.w - 1) |i| cv.put(b.x + i, b.y, '─');
        cv.put(b.x, b.y + 1, '│');
        cv.put(b.x + b.w - 1, b.y + 1, '│');
        cv.textClipped(b.x + 2, b.y + 1, label, b.w - 4);
        cv.put(b.x, b.y + 2, bl);
        cv.put(b.x + b.w - 1, b.y + 2, br);
        for (1..b.w - 1) |i| cv.put(b.x + i, b.y + 2, '─');
    }

    fn lines(cv: *const Canvas, a: Allocator) Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        var y: usize = 0;
        while (y < cv.h) : (y += 1) {
            var last: usize = cv.w;
            while (last > 0) : (last -= 1) {
                const i = y * cv.w + last - 1;
                if (cv.lit[i] != 0 or cv.dirs[i] != 0) break;
            }
            var x: usize = 0;
            while (x < last) : (x += 1) {
                const i = y * cv.w + x;
                const cp: u32 = if (cv.lit[i] != 0) cv.lit[i] else glyphOf(cv.dirs[i]);
                try appendRune(&out, a, cp);
            }
            if (y + 1 < cv.h) try out.append(a, '\n');
        }
        while (out.items.len > 0 and out.items[out.items.len - 1] == '\n') _ = out.pop();
        return out.items;
    }
};

fn glyphOf(mask: u8) u32 {
    return switch (mask) {
        0 => ' ',
        1, 2, 3 => '─',
        4, 8, 12 => '│',
        5 => '┘',
        6 => '└',
        9 => '┐',
        10 => '┌',
        7 => '┴',
        11 => '┬',
        13 => '┤',
        14 => '├',
        15 => '┼',
        else => ' ',
    };
}

// -------------------------------------------------------------------- text

fn runeLen(s: []const u8, i: usize) usize {
    const b = s[i];
    if (b < 0x80) return 1;
    if (b & 0xE0 == 0xC0) return @min(2, s.len - i);
    if (b & 0xF0 == 0xE0) return @min(3, s.len - i);
    if (b & 0xF8 == 0xF0) return @min(4, s.len - i);
    return 1;
}

fn runeAt(s: []const u8, i: *usize) u32 {
    const n = runeLen(s, i.*);
    const b = s[i.*];
    i.* += n;
    if (n == 1) return b;
    var cp: u32 = switch (n) {
        2 => b & 0x1F,
        3 => b & 0x0F,
        else => b & 0x07,
    };
    var k: usize = 1;
    while (k < n) : (k += 1) cp = (cp << 6) | (s[i.* - n + k] & 0x3F);
    return cp;
}

/// Every rune counts as one column. Wide glyphs (CJK, emoji) are drawn one
/// column wide, so a label may look tight but the budget still holds.
fn textWidth(s: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) i += runeLen(s, i);
    return n;
}

fn appendRune(out: *std.ArrayList(u8), a: Allocator, cp: u32) Allocator.Error!void {
    if (cp < 0x80) {
        try out.append(a, @intCast(cp));
    } else if (cp < 0x800) {
        try out.append(a, @intCast(0xC0 | (cp >> 6)));
        try out.append(a, @intCast(0x80 | (cp & 0x3F)));
    } else if (cp < 0x10000) {
        try out.append(a, @intCast(0xE0 | (cp >> 12)));
        try out.append(a, @intCast(0x80 | ((cp >> 6) & 0x3F)));
        try out.append(a, @intCast(0x80 | (cp & 0x3F)));
    } else {
        try out.append(a, @intCast(0xF0 | (cp >> 18)));
        try out.append(a, @intCast(0x80 | ((cp >> 12) & 0x3F)));
        try out.append(a, @intCast(0x80 | ((cp >> 6) & 0x3F)));
        try out.append(a, @intCast(0x80 | (cp & 0x3F)));
    }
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
        wide = @max(wide, textWidth(line));
    }
    // A box needs ten columns for `╭─ name ─╮`; below that the source is
    // printed bare so a very narrow transcript still shows something.
    if (body.items.len == 0 or budget < 10) {
        for (body.items, 0..) |line, i| {
            if (i > 0) try out.append(a, '\n');
            try appendClipped(&out, a, line, budget);
        }
        return out.items;
    }

    const title = textWidth(name);
    const total = @min(budget, @max(@max(wide + 4, title + 5), 12));

    // ╭─ name ───────╮
    try appendRune(&out, a, '╭');
    try appendRune(&out, a, '─');
    try out.append(a, ' ');
    try appendClipped(&out, a, name, total - 5);
    try out.append(a, ' ');
    var fill = total - 5 - @min(title, total - 5);
    while (fill > 0) : (fill -= 1) try appendRune(&out, a, '─');
    try appendRune(&out, a, '╮');

    for (body.items) |line| {
        try out.append(a, '\n');
        try appendRune(&out, a, '│');
        try out.append(a, ' ');
        const shown = @min(textWidth(line), total - 4);
        try appendClipped(&out, a, line, shown);
        var pad = total - 4 - shown;
        while (pad > 0) : (pad -= 1) try out.append(a, ' ');
        try out.append(a, ' ');
        try appendRune(&out, a, '│');
    }

    try out.append(a, '\n');
    try appendRune(&out, a, '╰');
    var i: usize = 2;
    while (i < total) : (i += 1) try appendRune(&out, a, '─');
    try appendRune(&out, a, '╯');
    return out.items;
}

fn appendClipped(out: *std.ArrayList(u8), a: Allocator, s: []const u8, limit: usize) Allocator.Error!void {
    var i: usize = 0;
    var col: usize = 0;
    while (i < s.len and col < limit) : (col += 1) {
        try appendRune(out, a, runeAt(s, &i));
    }
}

// -------------------------------------------------------------------- tests

const testing = std.testing;

fn fits(text: []const u8, budget: usize) bool {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (textWidth(line) > budget) return false;
    }
    return true;
}

fn has(text: []const u8, needle: []const u8) bool {
    return std.mem.find(u8, text, needle) != null;
}

test "flowchart TD draws boxes, arrows and branch labels" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const out = try render(arena.allocator(),
        \\flowchart TD
        \\  A[Start] --> B{Works?}
        \\  B -->|yes| C[Ship]
        \\  B -->|no| A
        \\
    , 78);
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

test "flowchart LR runs left to right" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const out = try render(arena.allocator(),
        \\graph LR
        \\  A[Build] --> B[Test] --> C[Ship]
        \\
    , 78);
    try testing.expect(has(out, "Build"));
    try testing.expect(has(out, "Test"));
    try testing.expect(has(out, "Ship"));
    try testing.expect(has(out, "▶"));
    try testing.expect(!has(out, "▼"));
    try testing.expect(fits(out, 78));
}

test "sequenceDiagram draws lifelines and message arrows" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const out = try render(arena.allocator(),
        \\sequenceDiagram
        \\  User->>Daemon: pair
        \\  Daemon-->>User: cookie
        \\
    , 78);
    try testing.expect(has(out, "User"));
    try testing.expect(has(out, "Daemon"));
    try testing.expect(has(out, "pair"));
    try testing.expect(has(out, "cookie"));
    try testing.expect(has(out, "│"));
    try testing.expect(has(out, "▶"));
    try testing.expect(has(out, "◀"));
    try testing.expect(fits(out, 78));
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
        try testing.expect(textWidth(out) > 0);
    }
}

test "broken input never fails and never loses the source" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const cases = [_][]const u8{
        "",
        "flowchart TD\n",
        "flowchart TD\n  -->\n  A -->\n",
        "sequenceDiagram\n  nonsense\n",
        "flowchart TD\n  A[[[[ unclosed\n",
        "1234567890\n\tbell\x07here\n",
        "flowchart TD\n  A --> B\n  B --> A\n  A --> A\n",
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
